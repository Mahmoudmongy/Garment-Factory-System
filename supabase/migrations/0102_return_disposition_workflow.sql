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

-- The order lock is the serialization point for deliveries, returns and
-- return credit notes. All these operations lock order first, then customer.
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

  perform 1 from public.production_orders where id = v_order_id for update;
  perform 1 from public.customers where id = v_customer_id for update;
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

-- A credited stock return is no longer available for redelivery. This prevents
-- giving the customer both a credit and a replacement for the same pieces.
create or replace function public.rpc_create_delivery_lines(
  p_order uuid,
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
  v_order public.production_orders;
  v_row public.deliveries;
  v_line record;
  v_finished integer;
  v_delivered integer;
  v_stock_returned integer;
  v_total integer := 0;
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'order', p_order, 'lines', p_lines, 'date', p_date, 'notes', p_notes
  ));
  v_prev jsonb;
  v_result jsonb;
begin
  perform public.fn_require('production.delivery.create');

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    perform public.fn_raise('E_REQUIRED', 'enter at least one delivery line');
  end if;

  select * into v_order from public.production_orders
   where id = p_order for update;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'order not found'); end if;

  v_prev := public.fn_replay('rpc_create_delivery_lines', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  if exists (
    select 1 from public.deliveries d
    join public.delivery_lines dl on dl.delivery_id = d.id
    where d.order_id = p_order and dl.legacy_unallocated
  ) then
    perform public.fn_raise('E_LEGACY_DELIVERY_UNALLOCATED',
      'allocate the old delivery documents by colour and size before creating another delivery');
  end if;

  if exists (
    select 1 from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
    where coalesce(btrim(size), '') = '' or coalesce(quantity, 0) <= 0
  ) then
    perform public.fn_raise('E_INVALID', 'each line needs a size and a positive quantity');
  end if;

  if exists (
    select 1 from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
    group by coalesce(colour, ''), size having count(*) > 1
  ) then
    perform public.fn_raise('E_DUPLICATE', 'combine duplicate colour/size lines');
  end if;

  for v_line in
    select coalesce(x.colour, '') as color, x.size, x.quantity
    from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
  loop
    select coalesce(sum(wr.accepted), 0)::integer into v_finished
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles b on b.id = wa.bundle_id
    join public.production_order_stages st
      on st.order_id = b.order_id and st.stage_code = wa.stage_code
    where b.order_id = p_order
      and coalesce(b.color, '') = v_line.color
      and coalesce(b.size, '') = v_line.size
      and st.seq = (select max(seq) from public.production_order_stages where order_id = p_order);

    select coalesce(sum(dl.quantity), 0)::integer into v_delivered
    from public.delivery_lines dl
    join public.deliveries d on d.id = dl.delivery_id
    where d.order_id = p_order and not dl.legacy_unallocated
      and dl.color = v_line.color and dl.size = v_line.size;

    select coalesce(sum(greatest(rl.quantity - coalesce((
             select sum(crcl.quantity)::integer
               from public.customer_return_credit_lines crcl
              where crcl.return_line_id = rl.id and crcl.is_active
           ), 0), 0)), 0)::integer into v_stock_returned
    from public.customer_returns cr
    join public.customer_return_lines rl on rl.return_id = cr.id
    where cr.order_id = p_order and cr.status = 'active'
      and rl.disposition = 'stock'
      and rl.color = v_line.color and rl.size = v_line.size;

    if v_delivered + v_line.quantity > v_finished + v_stock_returned then
      perform public.fn_raise('E_INVALID',
        'delivery quantity exceeds the ready balance for colour/size ' ||
        v_line.color || '/' || v_line.size);
    end if;
    v_total := v_total + v_line.quantity;
  end loop;

  insert into public.deliveries
    (order_id, code, quantity, delivery_date, unit_price, notes, created_by)
  values
    (p_order, public.fn_next_code('DLV'), v_total, coalesce(p_date, current_date),
     v_order.unit_price, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  returning * into v_row;

  insert into public.delivery_lines (delivery_id, color, size, quantity)
  select v_row.id, coalesce(x.colour, ''), x.size, x.quantity
  from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer);

  v_result := to_jsonb(v_row) || jsonb_build_object('lines', p_lines);
  perform public.fn_audit('insert', 'deliveries', v_row.id::text, null, v_result);
  perform public.fn_remember('rpc_create_delivery_lines', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

create or replace function public.rpc_void_customer_return(
  p_id uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_row public.customer_returns;
  v_order_id uuid;
  v_hash text := public.fn_request_hash(jsonb_build_object('id', p_id, 'reason', p_reason));
  v_prev jsonb;
  v_variant record;
  v_finished integer;
  v_delivered integer;
  v_other_stock_returns integer;
begin
  perform public.fn_require('production.delivery.return');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'enter a reason of at least 3 characters');
  end if;

  select order_id into v_order_id from public.customer_returns where id = p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'return document not found'); end if;

  perform 1 from public.production_orders where id = v_order_id for update;
  select * into v_row from public.customer_returns where id = p_id for update;

  v_prev := public.fn_replay('rpc_void_customer_return', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;
  if v_row.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'return document is already voided');
  end if;

  if exists (
    select 1
      from public.customer_return_lines rl
      join public.customer_return_credit_lines crcl
        on crcl.return_line_id = rl.id and crcl.is_active
     where rl.return_id = v_row.id
  ) then
    perform public.fn_raise('E_RETURN_HAS_ACTIVE_CREDIT_NOTE',
      'void the active credit note before voiding this return');
  end if;

  for v_variant in
    select distinct rl.color, rl.size
      from public.customer_return_lines rl
     where rl.return_id = v_row.id and rl.disposition = 'stock'
  loop
    select coalesce(sum(wr.accepted), 0)::integer into v_finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles b on b.id = wa.bundle_id
      join public.production_order_stages st
        on st.order_id = b.order_id and st.stage_code = wa.stage_code
     where b.order_id = v_row.order_id
       and coalesce(b.color, '') = coalesce(v_variant.color, '')
       and coalesce(b.size, '') = coalesce(v_variant.size, '')
       and st.seq = (select max(seq) from public.production_order_stages where order_id = v_row.order_id);

    select coalesce(sum(dl.quantity), 0)::integer into v_delivered
      from public.delivery_lines dl
      join public.deliveries d on d.id = dl.delivery_id
     where d.order_id = v_row.order_id and not dl.legacy_unallocated
       and dl.color = v_variant.color and dl.size = v_variant.size;

    select coalesce(sum(greatest(rl.quantity - coalesce((
             select sum(crcl.quantity)::integer
               from public.customer_return_credit_lines crcl
              where crcl.return_line_id = rl.id and crcl.is_active
           ), 0), 0)), 0)::integer into v_other_stock_returns
      from public.customer_returns cr
      join public.customer_return_lines rl on rl.return_id = cr.id
     where cr.order_id = v_row.order_id and cr.status = 'active'
       and cr.id <> v_row.id and rl.disposition = 'stock'
       and rl.color = v_variant.color and rl.size = v_variant.size;

    if v_delivered > v_finished + v_other_stock_returns then
      perform public.fn_raise('E_RETURN_ALREADY_USED',
        'cannot void this return because its uncredited stock allowance for ' ||
        v_variant.color || '/' || v_variant.size || ' has been used by a later delivery');
    end if;
  end loop;

  update public.customer_returns
     set status = 'voided', void_reason = btrim(p_reason),
         voided_by = auth.uid(), voided_at = now()
   where id = p_id returning * into v_row;

  perform public.fn_audit('void', 'customer_returns', p_id::text, null, to_jsonb(v_row), p_reason);
  perform public.fn_remember('rpc_void_customer_return', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$function$;

create or replace view public.v_ui_orders
with (security_invoker = true)
as
select o.id, o.code, o.customer_id, c.name as customer_name, c.name as customer,
       o.model, o.model as model_name, o.unit_price, o.unit_price as piece_price,
       o.quantity, o.order_date, o.due_date, o.closed_at, o.status, o.notes,
       o.template_id, o.model_image_path,
       coalesce(dq.delivered, 0) as delivered_quantity,
       coalesce(dq.delivered, 0) as delivered,
       coalesce(fq.finished, 0) as finished_quantity,
       coalesce(cq.cut, 0) as cut_quantity,
       coalesce(bq.bundles, 0) as bundle_count,
       coalesce(rq.ready, 0) as ready_quantity,
       case when o.quantity > 0
            then round(coalesce(cq.cut, 0)::numeric / o.quantity::numeric * 100)::integer
            else 0 end as cut_percent,
       coalesce(rq.returned, 0) as returned_quantity
  from public.production_orders o
  join public.customers c on c.id = o.customer_id
  left join lateral (
    select sum(d.quantity)::integer as delivered from public.deliveries d where d.order_id = o.id
  ) dq on true
  left join lateral (
    select sum(b.quantity)::integer as cut from public.bundles b where b.order_id = o.id
  ) cq on true
  left join lateral (
    select count(*)::integer as bundles from public.bundles b where b.order_id = o.id
  ) bq on true
  left join lateral (
    select sum(wr.accepted)::integer as finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles b on b.id = wa.bundle_id
      join public.production_order_stages st on st.order_id = b.order_id and st.stage_code = wa.stage_code
     where b.order_id = o.id
       and st.seq = (select max(s2.seq) from public.production_order_stages s2 where s2.order_id = o.id)
  ) fq on true
  left join lateral (
    select coalesce(sum(rl.quantity), 0)::integer as returned,
           coalesce(sum(greatest(rl.quantity - coalesce((
             select sum(crcl.quantity)::integer
               from public.customer_return_credit_lines crcl
              where crcl.return_line_id = rl.id and crcl.is_active
           ), 0), 0)) filter (where rl.disposition = 'stock'), 0)::integer as returned_stock
      from public.customer_returns cr
      join public.customer_return_lines rl on rl.return_id = cr.id
     where cr.order_id = o.id and cr.status = 'active'
  ) ret_totals on true
  left join lateral (
    select greatest(coalesce(fq2.finished, 0) - coalesce(dq2.delivered, 0)
                    + coalesce(ret_totals.returned_stock, 0), 0)::integer as ready,
           coalesce(ret_totals.returned, 0)::integer as returned
      from (select coalesce(sum(wr.accepted), 0)::integer as finished
              from public.work_receipts wr
              join public.work_assignments wa on wa.id = wr.assignment_id
              join public.bundles b on b.id = wa.bundle_id
              join public.production_order_stages st on st.order_id = b.order_id and st.stage_code = wa.stage_code
             where b.order_id = o.id
               and st.seq = (select max(s3.seq) from public.production_order_stages s3 where s3.order_id = o.id)
           ) fq2,
           (select coalesce(sum(d.quantity), 0)::integer as delivered
              from public.deliveries d where d.order_id = o.id
           ) dq2
  ) rq on true;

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
security invoker
set search_path = public, pg_temp
as $function$
  select case when public.has_permission('customer.financial.view')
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


-- Keep the standalone/manual credit-note RPC on the same lock order as
-- automatic scrap credits and customer-return creation.
create or replace function public.rpc_create_return_credit_note(
  p_return uuid,
  p_lines jsonb,
  p_reason text,
  p_date date default current_date,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_customer uuid;
  v_order uuid;
  v_return public.customer_returns;
  v_line record;
  v_return_line public.customer_return_lines;
  v_unit_price numeric(14,2);
  v_credited integer;
  v_total numeric(14,2) := 0;
  v_note public.credit_notes;
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'return', p_return, 'lines', p_lines, 'reason', p_reason, 'date', p_date
  ));
  v_prev jsonb;
  v_result jsonb;
begin
  perform public.fn_require('customer.creditnote.create');

  if p_return is null then
    perform public.fn_raise('E_REQUIRED', 'select a customer return');
  end if;
  if nullif(btrim(p_key), '') is null then
    perform public.fn_raise('E_REQUIRED', 'an idempotency key is required');
  end if;
  if coalesce(jsonb_typeof(p_lines), '') <> 'array'
     or jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'select at least one returned line');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a credit note reason of at least 3 characters is required');
  end if;
  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the credit note date is required and cannot be in the future');
  end if;

  if exists (
    select 1
      from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer)
     where return_line_id is null or coalesce(quantity, 0) <= 0
  ) then
    perform public.fn_raise('E_INVALID', 'each credit line needs a return line and positive quantity');
  end if;
  if (select count(*) from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer))
     <> (select count(distinct return_line_id) from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer)) then
    perform public.fn_raise('E_DUPLICATE', 'a return line can appear only once in a credit note');
  end if;

  select cr.order_id, po.customer_id
    into v_order, v_customer
    from public.customer_returns cr
    join public.production_orders po on po.id = cr.order_id
   where cr.id = p_return;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer return not found');
  end if;

  -- Serialize return and credit-note operations on the order first, then lock its customer.
  -- This matches rpc_create_customer_return and avoids order/customer lock inversion.
  perform 1 from public.production_orders where id = v_order for update;
  perform 1 from public.customers where id = v_customer for update;
  select * into v_return from public.customer_returns where id = p_return for update;

  v_prev := public.fn_replay('rpc_create_return_credit_note', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  if v_return.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'a voided return cannot be credited');
  end if;

  select d.unit_price
    into v_unit_price
    from public.deliveries d
   where d.id = v_return.delivery_id;
  if not found or v_unit_price is null then
    perform public.fn_raise('E_INVALID', 'the original delivery price is unavailable');
  end if;

  for v_line in
    select * from jsonb_to_recordset(p_lines)
      as x(return_line_id uuid, quantity integer)
  loop
    select * into v_return_line
      from public.customer_return_lines
     where id = v_line.return_line_id
       and return_id = p_return
     for update;
    if not found then
      perform public.fn_raise('E_INVALID', 'a selected line does not belong to this return');
    end if;
    if v_return_line.disposition = 'rework' then
      perform public.fn_raise('E_RETURN_REWORK_NOT_CREDITABLE',
        'pieces returned for repair cannot be credited to the customer');
    end if;

    select coalesce(sum(crcl.quantity), 0)::integer
      into v_credited
      from public.customer_return_credit_lines crcl
      join public.credit_notes cn on cn.id = crcl.credit_note_id and cn.status = 'active'
     where crcl.return_line_id = v_return_line.id;

    if v_line.quantity > v_return_line.quantity - v_credited then
      perform public.fn_raise('E_RETURN_ALREADY_CREDITED',
        'credit quantity exceeds the uncredited quantity on this return line');
    end if;

    v_total := v_total + (v_line.quantity * v_unit_price);
  end loop;

  v_total := public.fn_money(v_total);
  if v_total <= 0 then
    perform public.fn_raise('E_INVALID', 'the credit note total must be greater than zero');
  end if;

  insert into public.credit_notes
    (code, customer_id, invoice_id, amount, note_date, reason,
     idempotency_key, created_by)
  values
    (public.fn_next_code('CN'), v_customer, null, v_total, p_date,
     'مرتجع ' || v_return.code || ' — ' || btrim(p_reason),
     p_key, auth.uid())
  returning * into v_note;

  insert into public.customer_return_credit_lines
    (credit_note_id, return_line_id, quantity, unit_price)
  select v_note.id, x.return_line_id, x.quantity, v_unit_price
    from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer);

  perform public.fn_audit('insert', 'credit_notes', v_note.id::text, null,
    to_jsonb(v_note) || jsonb_build_object('return_id', p_return, 'return_lines', p_lines));
  v_result := to_jsonb(v_note) || jsonb_build_object(
    'return_id', p_return, 'credited_quantity',
    (select sum(x.quantity)::integer from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer)),
    'unit_price', v_unit_price, 'amount', v_total
  );
  perform public.fn_remember('rpc_create_return_credit_note', p_key, v_hash, v_result);
  return v_result;
end;
$function$;


commit;
