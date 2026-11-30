-- ============================================================================
-- 0102 — explicit return workflow and automatic credit for scrapped garments.
--
-- Rework returns stay financially neutral while pending. Once reprocessing is
-- approved, they become stock available for redelivery. Stock returns remain
-- eligible for an explicit credit-note approval. Scrap returns create their
-- credit note atomically with the return, using the original delivery price.
-- ============================================================================
begin;

alter table public.customer_return_lines
  add column if not exists rework_status text not null default 'not_required'
    check (rework_status in ('not_required', 'pending', 'completed')),
  add column if not exists rework_completed_at timestamptz,
  add column if not exists rework_completed_by uuid;

update public.customer_return_lines
   set rework_status = 'pending'
 where disposition = 'rework'
   and rework_status = 'not_required';

comment on column public.customer_return_lines.rework_status is
  'Rework workflow: pending until repair is approved; completed lines become stock available for redelivery.';
comment on column public.customer_return_lines.rework_completed_at is
  'Timestamp when a pending rework return was approved as ready for redelivery.';
comment on column public.customer_return_lines.rework_completed_by is
  'User who approved completion of returned-garment rework.';

-- The order lock is still the serialization point for deliveries and returns.
-- For scrap, acquire the customer lock first to match the customer-credit RPC
-- lock order and avoid customer/order deadlocks.
create or replace function public.rpc_create_customer_return(
  p_delivery uuid,
  p_lines jsonb,
  p_date date default null,
  p_notes text default null,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_delivery public.deliveries;
  v_order_id uuid;
  v_customer_id uuid;
  v_line record;
  v_delivery_line public.delivery_lines;
  v_row public.customer_returns;
  v_already integer;
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'delivery', p_delivery, 'lines', p_lines, 'date', p_date, 'notes', p_notes
  ));
  v_prev jsonb;
  v_result jsonb;
  v_credit_lines jsonb;
  v_auto_credit_note jsonb;
begin
  perform public.fn_require('production.delivery.return');

  if nullif(btrim(p_key), '') is null then
    perform public.fn_raise('E_REQUIRED', 'an idempotency key is required for a customer return');
  end if;

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    perform public.fn_raise('E_REQUIRED', 'enter at least one return line');
  end if;

  select d.order_id, po.customer_id
    into v_order_id, v_customer_id
    from public.deliveries d
    join public.production_orders po on po.id = d.order_id
   where d.id = p_delivery;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'delivery document not found');
  end if;

  if exists (
    select 1
      from jsonb_to_recordset(p_lines) as x(delivery_line_id uuid, quantity integer, reason text, disposition text)
     where delivery_line_id is null
        or coalesce(quantity, 0) <= 0
        or coalesce(length(btrim(reason)), 0) = 0
        or coalesce(disposition, '') not in ('rework', 'scrap', 'stock')
  ) then
    perform public.fn_raise('E_INVALID', 'each return line needs a delivery line, quantity, reason and disposition');
  end if;

  if (
    select count(*) from jsonb_to_recordset(p_lines)
      as x(delivery_line_id uuid, quantity integer, reason text, disposition text)
  ) <> (
    select count(distinct delivery_line_id) from jsonb_to_recordset(p_lines)
      as x(delivery_line_id uuid, quantity integer, reason text, disposition text)
  ) then
    perform public.fn_raise('E_DUPLICATE', 'a delivery line can appear only once in a return');
  end if;

  -- Scrap is an automatic financial credit, so the caller must have both the
  -- operational return permission and the existing credit-note create permission.
  if exists (
    select 1 from jsonb_to_recordset(p_lines)
      as x(delivery_line_id uuid, quantity integer, reason text, disposition text)
     where disposition = 'scrap'
  ) then
    perform public.fn_require('customer.creditnote.create');
  end if;

  perform 1 from public.customers where id = v_customer_id for update;
  perform 1 from public.production_orders where id = v_order_id for update;
  select * into v_delivery
    from public.deliveries
   where id = p_delivery
   for update;

  v_prev := public.fn_replay('rpc_create_customer_return', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.customer_returns
    (code, order_id, delivery_id, returned_on, notes, created_by, idempotency_key, request_hash)
  values
    (public.fn_next_code('RET'), v_delivery.order_id, v_delivery.id,
     coalesce(p_date, current_date),
     nullif(btrim(coalesce(p_notes, '')), ''), auth.uid(), p_key, v_hash)
  returning * into v_row;

  for v_line in
    select * from jsonb_to_recordset(p_lines)
      as x(delivery_line_id uuid, quantity integer, reason text, disposition text)
  loop
    select * into v_delivery_line
      from public.delivery_lines
     where id = v_line.delivery_line_id
       and delivery_id = v_delivery.id
     for update;

    if not found or v_delivery_line.legacy_unallocated then
      perform public.fn_raise('E_LEGACY_DELIVERY_UNALLOCATED',
        'this delivery line has no verified colour/size allocation');
    end if;

    select coalesce(sum(rl.quantity), 0)::integer
      into v_already
      from public.customer_return_lines rl
      join public.customer_returns cr on cr.id = rl.return_id
     where rl.delivery_line_id = v_delivery_line.id
       and cr.status = 'active';

    if v_line.quantity > v_delivery_line.quantity - v_already then
      perform public.fn_raise('E_RETURN_EXCEEDS_DELIVERY',
        'return quantity exceeds the unreturned quantity on the original delivery line');
    end if;

    insert into public.customer_return_lines
      (return_id, delivery_line_id, color, size, quantity, reason, disposition, rework_status)
    values
      (v_row.id, v_delivery_line.id, v_delivery_line.color, v_delivery_line.size,
       v_line.quantity, btrim(v_line.reason), v_line.disposition,
       case when v_line.disposition = 'rework' then 'pending' else 'not_required' end);
  end loop;

  -- Only scrap is credited automatically. Stock remains available for an
  -- explicit finance decision; rework remains pending and never changes AR.
  select coalesce(jsonb_agg(jsonb_build_object(
           'return_line_id', rl.id, 'quantity', rl.quantity
         )), '[]'::jsonb)
    into v_credit_lines
    from public.customer_return_lines rl
   where rl.return_id = v_row.id
     and rl.disposition = 'scrap';

  if jsonb_array_length(v_credit_lines) > 0 then
    v_auto_credit_note := public.rpc_create_return_credit_note(
      v_row.id,
      v_credit_lines,
      'إعدام مرتجع تلقائي — ' || v_row.code,
      coalesce(p_date, current_date),
      'ret-scrap-credit-' || md5(p_key)
    );
  end if;

  v_result := to_jsonb(v_row) || jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(to_jsonb(rl)), '[]'::jsonb)
                from public.customer_return_lines rl where rl.return_id = v_row.id),
    'automatic_credit_note', v_auto_credit_note
  );
  perform public.fn_audit('insert', 'customer_returns', v_row.id::text, null, v_result);
  perform public.fn_remember('rpc_create_customer_return', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

revoke execute on function public.rpc_create_customer_return(uuid, jsonb, date, text, text)
  from public, anon;
grant execute on function public.rpc_create_customer_return(uuid, jsonb, date, text, text)
  to authenticated, service_role;

-- Complete a pending rework line. It transitions to stock only after explicit
-- approval, so it cannot be redelivered while still marked as awaiting repair.
create or replace function public.rpc_complete_customer_return_rework(
  p_return_line uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_return_id uuid;
  v_order_id uuid;
  v_return public.customer_returns;
  v_old public.customer_return_lines;
  v_new public.customer_return_lines;
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'return_line', p_return_line, 'reason', p_reason
  ));
  v_prev jsonb;
  v_result jsonb;
begin
  perform public.fn_require('production.delivery.return');

  if nullif(btrim(p_key), '') is null then
    perform public.fn_raise('E_REQUIRED', 'an idempotency key is required');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'enter a rework completion reason of at least 3 characters');
  end if;

  select rl.return_id, cr.order_id
    into v_return_id, v_order_id
    from public.customer_return_lines rl
    join public.customer_returns cr on cr.id = rl.return_id
   where rl.id = p_return_line;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'return line not found');
  end if;

  perform 1 from public.production_orders where id = v_order_id for update;
  select * into v_return from public.customer_returns where id = v_return_id for update;
  select * into v_old from public.customer_return_lines where id = p_return_line for update;

  v_prev := public.fn_replay('rpc_complete_customer_return_rework', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_return.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'a voided return cannot complete rework');
  end if;
  if v_old.disposition <> 'rework' or v_old.rework_status <> 'pending' then
    perform public.fn_raise('E_INVALID', 'only pending rework return lines can be completed');
  end if;

  update public.customer_return_lines
     set disposition = 'stock',
         rework_status = 'completed',
         rework_completed_at = now(),
         rework_completed_by = auth.uid()
   where id = p_return_line
  returning * into v_new;

  v_result := to_jsonb(v_new) || jsonb_build_object(
    'return_id', v_return_id, 'redelivery_available', true
  );
  perform public.fn_audit('update', 'customer_return_lines', p_return_line::text,
    to_jsonb(v_old), v_result, p_reason);
  perform public.fn_remember('rpc_complete_customer_return_rework', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

revoke all on function public.rpc_complete_customer_return_rework(uuid, text, text)
  from public, anon;
grant execute on function public.rpc_complete_customer_return_rework(uuid, text, text)
  to authenticated, service_role;

-- Expose credit-note identifiers only to users who can reverse those notes.
-- The return read model remains usable by production users without granting
-- them direct SELECT access to the customer financial ledger.
create or replace function public.fn_ui_active_return_credit_notes(p_return_line uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select case when public.has_permission('customer.creditnote.void')
    then coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', cn.id, 'code', cn.code, 'amount', cn.amount
             ) order by cn.note_date, cn.code)
        from public.customer_return_credit_lines crcl
        join public.credit_notes cn on cn.id = crcl.credit_note_id and cn.status = 'active'
       where crcl.return_line_id = p_return_line and crcl.is_active
    ), '[]'::jsonb)
    else '[]'::jsonb
  end;
$function$;

revoke all on function public.fn_ui_active_return_credit_notes(uuid) from public, anon;
grant execute on function public.fn_ui_active_return_credit_notes(uuid) to authenticated, service_role;

-- Return rows expose active credit-note identifiers so users can reverse the
-- financial note first and then reverse the operational return when necessary.
create or replace view public.v_ui_customer_returns
with (security_invoker = true)
as
select cr.id as return_id,
       cr.order_id,
       cr.delivery_id,
       d.code as delivery_code,
       cr.code,
       cr.returned_on,
       cr.status,
       cr.void_reason,
       rl.id as return_line_id,
       rl.delivery_line_id,
       rl.color as colour,
       rl.size,
       rl.quantity,
       rl.reason,
       rl.disposition,
       -- Preserve the existing public column order; append new columns only.
       coalesce((
         select sum(crcl.quantity)::integer
           from public.customer_return_credit_lines crcl
          where crcl.return_line_id = rl.id and crcl.is_active
       ), 0)::integer as credited_quantity,
       case when rl.disposition = 'rework' then 0
            else greatest(rl.quantity - coalesce((
              select sum(crcl.quantity)::integer
                from public.customer_return_credit_lines crcl
               where crcl.return_line_id = rl.id and crcl.is_active
            ), 0), 0)::integer
       end as creditable_quantity,
       exists (
         select 1
           from public.customer_return_lines all_rl
           join public.customer_return_credit_lines all_crcl on all_crcl.return_line_id = all_rl.id
          where all_rl.return_id = cr.id and all_crcl.is_active
       ) as return_has_active_credit_note,
       rl.rework_status,
       rl.rework_completed_at,
       coalesce((
         select sum(crcl.amount)::numeric(14,2)
           from public.customer_return_credit_lines crcl
          where crcl.return_line_id = rl.id and crcl.is_active
       ), 0)::numeric(14,2) as credited_amount,
       public.fn_ui_active_return_credit_notes(rl.id) as active_credit_notes
  from public.customer_returns cr
  join public.deliveries d on d.id = cr.delivery_id
  join public.customer_return_lines rl on rl.return_id = cr.id;
revoke all on public.v_ui_customer_returns from public, anon;
grant select on public.v_ui_customer_returns to authenticated, service_role;

commit;
