-- 0098 — approve customer returns as credit notes only when explicitly requested.
--
-- Operational return registration never changes receivables. Rework returns are
-- not creditable; stock/scrap returns may be credited only through this explicit
-- accounting approval RPC. Amounts always use the unit price frozen on delivery.
begin;

create table if not exists public.customer_return_credit_lines (
  id uuid primary key default gen_random_uuid(),
  credit_note_id uuid not null references public.credit_notes(id) on delete restrict,
  return_line_id uuid not null references public.customer_return_lines(id) on delete restrict,
  quantity integer not null check (quantity > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),
  amount numeric(14,2) generated always as (round(quantity * unit_price, 2)) stored,
  created_at timestamptz not null default now(),
  unique (credit_note_id, return_line_id)
);

create index if not exists customer_return_credit_lines_return_line_idx
  on public.customer_return_credit_lines(return_line_id);

alter table public.customer_return_credit_lines enable row level security;
drop policy if exists customer_return_credit_lines_read on public.customer_return_credit_lines;
create policy customer_return_credit_lines_read on public.customer_return_credit_lines
  for select to authenticated
  using (public.has_permission('production.delivery.return')
      or public.has_permission('customer.creditnote.create'));
revoke all on public.customer_return_credit_lines from public, anon, authenticated;
grant select on public.customer_return_credit_lines to authenticated, service_role;

comment on table public.customer_return_credit_lines is
  'Approved quantities from a customer return that have been posted as credit notes; amounts use the original delivery unit price.';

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

  -- Keep the same customer-first financial lock order as invoice/payment RPCs.
  perform 1 from public.customers where id = v_customer for update;
  perform 1 from public.production_orders where id = v_order for update;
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

revoke all on function public.rpc_create_return_credit_note(uuid, jsonb, text, date, text)
  from public, anon;
grant execute on function public.rpc_create_return_credit_note(uuid, jsonb, text, date, text)
  to authenticated, service_role;

-- Small security-definer read helpers keep the return UI's credit summary
-- correct for production users who can inspect returns but cannot read the
-- customer financial ledger itself.
create or replace function public.fn_customer_return_credited_quantity(p_return_line uuid)
returns integer
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select case
    when public.has_permission('production.delivery.return')
      or public.has_permission('customer.creditnote.create')
    then coalesce((
      select sum(crcl.quantity)::integer
        from public.customer_return_credit_lines crcl
        join public.credit_notes cn on cn.id = crcl.credit_note_id and cn.status = 'active'
       where crcl.return_line_id = p_return_line
    ), 0)
    else 0
  end;
$function$;

create or replace function public.fn_customer_return_has_active_credit_note(p_return uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select case
    when public.has_permission('production.delivery.return')
      or public.has_permission('customer.creditnote.create')
    then exists (
      select 1
        from public.customer_return_lines rl
        join public.customer_return_credit_lines crcl on crcl.return_line_id = rl.id
        join public.credit_notes cn on cn.id = crcl.credit_note_id
       where rl.return_id = p_return and cn.status = 'active'
    )
    else false
  end;
$function$;

revoke all on function public.fn_customer_return_credited_quantity(uuid) from public, anon;
revoke all on function public.fn_customer_return_has_active_credit_note(uuid) from public, anon;
grant execute on function public.fn_customer_return_credited_quantity(uuid) to authenticated, service_role;
grant execute on function public.fn_customer_return_has_active_credit_note(uuid) to authenticated, service_role;

-- Keep the existing return read contract and append creditable/credited counts.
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
       public.fn_customer_return_credited_quantity(rl.id) as credited_quantity,
       case when rl.disposition = 'rework' then 0
            else greatest(rl.quantity - public.fn_customer_return_credited_quantity(rl.id), 0)::integer
       end as creditable_quantity,
       public.fn_customer_return_has_active_credit_note(cr.id) as return_has_active_credit_note
  from public.customer_returns cr
  join public.deliveries d on d.id = cr.delivery_id
  join public.customer_return_lines rl on rl.return_id = cr.id;

revoke all on public.v_ui_customer_returns from public, anon;
grant select on public.v_ui_customer_returns to authenticated, service_role;


-- A return with an active credit note cannot be voided until that credit note
-- itself is voided. This prevents an operational reversal from leaving a live
-- financial credit behind.
create or replace function public.fn_guard_customer_return_void_with_credit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
begin
  if old.status = 'active' and new.status = 'voided'
     and exists (
       select 1
         from public.customer_return_lines rl
         join public.customer_return_credit_lines crcl on crcl.return_line_id = rl.id
         join public.credit_notes cn on cn.id = crcl.credit_note_id
        where rl.return_id = old.id and cn.status = 'active'
     ) then
    perform public.fn_raise('E_RETURN_HAS_ACTIVE_CREDIT_NOTE',
      'void the active credit note before voiding this return');
  end if;
  return new;
end;
$function$;

drop trigger if exists customer_return_credit_void_guard on public.customer_returns;
create trigger customer_return_credit_void_guard
before update of status on public.customer_returns
for each row execute function public.fn_guard_customer_return_void_with_credit();

revoke all on function public.fn_guard_customer_return_void_with_credit() from public, anon, authenticated;

commit;
