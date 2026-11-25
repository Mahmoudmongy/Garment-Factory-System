-- 0062 — finished-garment delivery lines and customer returns.
--
-- A delivery used to store only a document total. The UI's colour/size matrix was
-- therefore presentation-only, and the "customer return" form had no real
-- finished-garment transaction. This migration records line-level deliveries
-- and append-only return documents linked to those exact lines.
--
-- Disposition effects are deliberately conservative:
--   * stock: counts as available finished stock for a later delivery
--   * rework: recorded as pending rework; no stage/wage reset is invented
--   * scrap: recorded; no automatic financial credit or inventory movement
-- The last two effects require the owner's production/accounting policy.

begin;

-- ---------------------------------------------------------------- permissions
insert into public.permissions (key, module, description_ar, is_active)
values ('production.delivery.return', 'production', 'تسجيل ومراجعة مرتجع القطع الجاهزة', true)
on conflict (key) do update
  set description_ar = excluded.description_ar,
      is_active = true;

-- Keep the return permission aligned with the roles already allowed to create
-- customer delivery documents. No additional role is silently empowered.
insert into public.role_permissions (role_id, permission_key)
select rp.role_id, 'production.delivery.return'
  from public.role_permissions rp
 where rp.permission_key = 'production.delivery.create'
on conflict do nothing;

-- ---------------------------------------------------------------- line ledger
create table if not exists public.delivery_lines (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.deliveries(id) on delete restrict,
  color text not null default '',
  size text not null,
  quantity integer not null check (quantity > 0),
  legacy_unallocated boolean not null default false,
  created_at timestamptz not null default now(),
  constraint delivery_lines_size_nonempty check (length(btrim(size)) > 0)
);

create index if not exists delivery_lines_delivery_idx
  on public.delivery_lines(delivery_id);
create index if not exists delivery_lines_variant_idx
  on public.delivery_lines(delivery_id, color, size);

-- Old delivery documents contain only a total. Preserve that total as an
-- explicitly unallocated line; never invent its colour/size distribution.
insert into public.delivery_lines (delivery_id, color, size, quantity, legacy_unallocated)
select d.id, '', 'غير محدد', d.quantity, true
  from public.deliveries d
 where not exists (
   select 1 from public.delivery_lines dl where dl.delivery_id = d.id
 );

create table if not exists public.customer_returns (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  order_id uuid not null references public.production_orders(id) on delete restrict,
  delivery_id uuid not null references public.deliveries(id) on delete restrict,
  returned_on date not null default current_date,
  notes text,
  status text not null default 'active'
    check (status in ('active', 'voided')),
  void_reason text,
  voided_by uuid,
  voided_at timestamptz,
  idempotency_key text,
  request_hash text,
  created_by uuid,
  created_at timestamptz not null default now()
);

create index if not exists customer_returns_order_idx
  on public.customer_returns(order_id, status, returned_on);
create index if not exists customer_returns_delivery_idx
  on public.customer_returns(delivery_id, status);

create table if not exists public.customer_return_lines (
  id uuid primary key default gen_random_uuid(),
  return_id uuid not null references public.customer_returns(id) on delete restrict,
  delivery_line_id uuid not null references public.delivery_lines(id) on delete restrict,
  color text not null default '',
  size text not null,
  quantity integer not null check (quantity > 0),
  reason text not null,
  disposition text not null
    check (disposition in ('rework', 'scrap', 'stock')),
  created_at timestamptz not null default now(),
  constraint customer_return_line_reason_nonempty check (length(btrim(reason)) > 0),
  constraint customer_return_line_size_nonempty check (length(btrim(size)) > 0),
  constraint customer_return_line_unique_delivery unique (return_id, delivery_line_id)
);

create index if not exists customer_return_lines_delivery_line_idx
  on public.customer_return_lines(delivery_line_id);
create index if not exists customer_return_lines_return_idx
  on public.customer_return_lines(return_id);

-- The product uses SELECT-only table access. Writes are performed only through
-- SECURITY DEFINER RPCs with explicit permission checks.
alter table public.delivery_lines enable row level security;
alter table public.customer_returns enable row level security;
alter table public.customer_return_lines enable row level security;

drop policy if exists delivery_lines_read on public.delivery_lines;
create policy delivery_lines_read on public.delivery_lines
  for select to authenticated
  using (public.has_permission('production.order.view'));

drop policy if exists customer_returns_read on public.customer_returns;
create policy customer_returns_read on public.customer_returns
  for select to authenticated
  using (public.has_permission('production.delivery.return'));

drop policy if exists customer_return_lines_read on public.customer_return_lines;
create policy customer_return_lines_read on public.customer_return_lines
  for select to authenticated
  using (public.has_permission('production.delivery.return'));

revoke all on table public.delivery_lines, public.customer_returns,
  public.customer_return_lines from public, anon, authenticated;
grant select on table public.delivery_lines to authenticated, service_role;
grant select on table public.customer_returns, public.customer_return_lines to authenticated, service_role;

-- ---------------------------------------------------------------- delivery RPC
-- The legacy total-only overload is revoked from authenticated users. All new
-- browser deliveries must submit colour/size/quantity lines.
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

  select * into v_order
    from public.production_orders
   where id = p_order
   for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;

  -- Re-check idempotency after the order lock so concurrent retries serialize.
  v_prev := public.fn_replay('rpc_create_delivery_lines', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  -- A legacy total-only delivery cannot be allocated to variants safely.
  if exists (
    select 1
      from public.deliveries d
      join public.delivery_lines dl on dl.delivery_id = d.id
     where d.order_id = p_order and dl.legacy_unallocated
  ) then
    perform public.fn_raise('E_LEGACY_DELIVERY_UNALLOCATED',
      'allocate the old delivery documents by colour and size before creating another delivery');
  end if;

  if exists (
    select 1
      from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
     where coalesce(btrim(size), '') = ''
        or coalesce(quantity, 0) <= 0
  ) then
    perform public.fn_raise('E_INVALID', 'each line needs a size and a positive quantity');
  end if;

  if exists (
    select 1
      from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
     group by coalesce(colour, ''), size
    having count(*) > 1
  ) then
    perform public.fn_raise('E_DUPLICATE', 'combine duplicate colour/size lines');
  end if;

  for v_line in
    select coalesce(x.colour, '') as color, x.size, x.quantity
      from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
  loop
    select coalesce(sum(wr.accepted), 0)::integer
      into v_finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles b on b.id = wa.bundle_id
      join public.production_order_stages st
        on st.order_id = b.order_id and st.stage_code = wa.stage_code
     where b.order_id = p_order
       and coalesce(b.color, '') = v_line.color
       and coalesce(b.size, '') = v_line.size
       and st.seq = (
         select max(seq) from public.production_order_stages where order_id = p_order
       );

    select coalesce(sum(dl.quantity), 0)::integer
      into v_delivered
      from public.delivery_lines dl
      join public.deliveries d on d.id = dl.delivery_id
     where d.order_id = p_order
       and not dl.legacy_unallocated
       and dl.color = v_line.color
       and dl.size = v_line.size;

    select coalesce(sum(rl.quantity), 0)::integer
      into v_stock_returned
      from public.customer_returns cr
      join public.customer_return_lines rl on rl.return_id = cr.id
     where cr.order_id = p_order
       and cr.status = 'active'
       and rl.disposition = 'stock'
       and rl.color = v_line.color
       and rl.size = v_line.size;

    if v_delivered + v_line.quantity > v_finished + v_stock_returned then
      perform public.fn_raise('E_INVALID',
        'delivery quantity exceeds the ready balance for colour/size ' ||
        v_line.color || '/' || v_line.size);
    end if;

    v_total := v_total + v_line.quantity;
  end loop;

  insert into public.deliveries (order_id, code, quantity, delivery_date, notes, created_by)
  values (p_order, public.fn_next_code('DLV'), v_total,
          coalesce(p_date, current_date),
          nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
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

revoke execute on function public.rpc_create_delivery(uuid, integer, date, text, text)
  from public, anon, authenticated;
revoke execute on function public.rpc_create_delivery_lines(uuid, jsonb, date, text, text)
  from public, anon;
grant execute on function public.rpc_create_delivery_lines(uuid, jsonb, date, text, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------- customer return RPC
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
  v_line record;
  v_delivery_line public.delivery_lines;
  v_row public.customer_returns;
  v_already integer;
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'delivery', p_delivery, 'lines', p_lines, 'date', p_date, 'notes', p_notes
  ));
  v_prev jsonb;
  v_result jsonb;
begin
  perform public.fn_require('production.delivery.return');

  if nullif(btrim(p_key), '') is null then
    perform public.fn_raise('E_REQUIRED', 'an idempotency key is required for a customer return');
  end if;

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    perform public.fn_raise('E_REQUIRED', 'enter at least one return line');
  end if;

  select order_id into v_order_id
    from public.deliveries
   where id = p_delivery;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'delivery document not found');
  end if;

  -- Serialize returns with delivery creation on the parent order.
  perform 1 from public.production_orders where id = v_order_id for update;
  select * into v_delivery
    from public.deliveries
   where id = p_delivery
   for update;

  v_prev := public.fn_replay('rpc_create_customer_return', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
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
      (return_id, delivery_line_id, color, size, quantity, reason, disposition)
    values
      (v_row.id, v_delivery_line.id, v_delivery_line.color, v_delivery_line.size,
       v_line.quantity, btrim(v_line.reason), v_line.disposition);
  end loop;

  v_result := to_jsonb(v_row) || jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(to_jsonb(rl)), '[]'::jsonb)
                from public.customer_return_lines rl where rl.return_id = v_row.id)
  );
  perform public.fn_audit('insert', 'customer_returns', v_row.id::text, null, v_result);
  perform public.fn_remember('rpc_create_customer_return', p_key, v_hash, v_result);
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

  select order_id into v_order_id
    from public.customer_returns
   where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'return document not found');
  end if;

  -- Match the order-first lock order used by delivery and return creation.
  perform 1 from public.production_orders where id = v_order_id for update;
  select * into v_row
    from public.customer_returns
   where id = p_id
   for update;

  v_prev := public.fn_replay('rpc_void_customer_return', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;
  if v_row.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'return document is already voided');
  end if;

  -- A stock return creates redelivery capacity only for its own colour/size.
  -- Do not compare order-wide totals: a returned Navy size M item must not be
  -- voidable merely because a different White size L return is still unused.
  -- Rework/scrap returns do not create stock capacity and therefore need no
  -- redelivery guard when they are reversed.
  for v_variant in
    select distinct rl.color, rl.size
      from public.customer_return_lines rl
     where rl.return_id = v_row.id
       and rl.disposition = 'stock'
  loop
    select coalesce(sum(wr.accepted), 0)::integer
      into v_finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles b on b.id = wa.bundle_id
      join public.production_order_stages st
        on st.order_id = b.order_id and st.stage_code = wa.stage_code
     where b.order_id = v_row.order_id
       and coalesce(b.color, '') = coalesce(v_variant.color, '')
       and coalesce(b.size, '') = coalesce(v_variant.size, '')
       and st.seq = (
         select max(seq) from public.production_order_stages where order_id = v_row.order_id
       );

    select coalesce(sum(dl.quantity), 0)::integer
      into v_delivered
      from public.delivery_lines dl
      join public.deliveries d on d.id = dl.delivery_id
     where d.order_id = v_row.order_id
       and not dl.legacy_unallocated
       and dl.color = v_variant.color
       and dl.size = v_variant.size;

    select coalesce(sum(rl.quantity), 0)::integer
      into v_other_stock_returns
      from public.customer_returns cr
      join public.customer_return_lines rl on rl.return_id = cr.id
     where cr.order_id = v_row.order_id
       and cr.status = 'active'
       and cr.id <> v_row.id
       and rl.disposition = 'stock'
       and rl.color = v_variant.color
       and rl.size = v_variant.size;

    if v_delivered > v_finished + v_other_stock_returns then
      perform public.fn_raise('E_RETURN_ALREADY_USED',
        'cannot void this return because its stock allowance for ' ||
        v_variant.color || '/' || v_variant.size ||
        ' has been used by a later delivery');
    end if;
  end loop;

  update public.customer_returns
     set status = 'voided', void_reason = btrim(p_reason),
         voided_by = auth.uid(), voided_at = now()
   where id = p_id
  returning * into v_row;

  perform public.fn_audit('void', 'customer_returns', p_id::text, null, to_jsonb(v_row), p_reason);
  perform public.fn_remember('rpc_void_customer_return', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$function$;

revoke execute on function public.rpc_create_customer_return(uuid, jsonb, date, text, text)
  from public, anon;
revoke execute on function public.rpc_void_customer_return(uuid, text, text)
  from public, anon;
grant execute on function public.rpc_create_customer_return(uuid, jsonb, date, text, text)
  to authenticated, service_role;
grant execute on function public.rpc_void_customer_return(uuid, text, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------- read models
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
       rl.disposition
  from public.customer_returns cr
  join public.deliveries d on d.id = cr.delivery_id
  join public.customer_return_lines rl on rl.return_id = cr.id;

revoke all on public.v_ui_customer_returns from public, anon;
grant select on public.v_ui_customer_returns to authenticated, service_role;

create or replace view public.v_order_timeline
with (security_invoker = true)
as
select o.id as order_id, o.created_at as at, 'created'::text as kind,
       'اتعمل الأمر ' || o.code as description, null::text as actor
  from public.production_orders o
union all
select b.order_id, b.created_at, 'cut'::text,
       'اتقص ' || b.quantity::text || ' قطعة ' || coalesce(b.color, '') || ' — ' || b.op_code,
       null::text
  from public.bundles b where b.status <> 'cancelled'
union all
select b.order_id, wr.created_at, 'stage'::text,
       'مرحلة ' || coalesce(s.name_ar, wa.stage_code) || ': مقبول ' ||
       coalesce(wr.accepted, 0)::text || '، مرفوض ' || coalesce(wr.rejected, 0)::text,
       e.full_name
  from public.work_receipts wr
  join public.work_assignments wa on wa.id = wr.assignment_id
  join public.bundles b on b.id = wa.bundle_id
  join public.employees e on e.id = wa.employee_id
  left join public.production_order_stages s
    on s.order_id = b.order_id and s.stage_code = wa.stage_code
union all
select d.order_id, d.created_at, 'delivery'::text,
       'اتسلم ' || d.quantity::text || ' قطعة — ' || d.code, null::text
  from public.deliveries d
union all
select cr.order_id, cr.created_at,
       case when cr.status = 'active' then 'return' else 'return_void' end,
       case when cr.status = 'active'
            then 'اتسجل مرتجع ' || cr.code
            else 'اتعكس المرتجع ' || cr.code end,
       null::text
  from public.customer_returns cr;

create or replace view public.v_ui_orders
with (security_invoker = true)
as
select o.id,
       o.code,
       o.customer_id,
       c.name as customer_name,
       c.name as customer,
       o.model,
       o.model as model_name,
       o.unit_price,
       o.unit_price as piece_price,
       o.quantity,
       o.order_date,
       o.due_date,
       o.closed_at,
       o.status,
       o.notes,
       o.template_id,
       o.model_image_path,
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
    select sum(d.quantity)::integer as delivered
      from public.deliveries d where d.order_id = o.id
  ) dq on true
  left join lateral (
    select sum(b.quantity)::integer as cut
      from public.bundles b where b.order_id = o.id
  ) cq on true
  left join lateral (
    select count(*)::integer as bundles
      from public.bundles b where b.order_id = o.id
  ) bq on true
  left join lateral (
    select sum(wr.accepted)::integer as finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles b on b.id = wa.bundle_id
      join public.production_order_stages s on s.order_id = b.order_id and s.stage_code = wa.stage_code
     where b.order_id = o.id
       and s.seq = (select max(s2.seq) from public.production_order_stages s2 where s2.order_id = o.id)
  ) fq on true
  left join lateral (
    select coalesce(sum(rl.quantity), 0)::integer as returned,
           coalesce(sum(rl.quantity) filter (where rl.disposition = 'stock'), 0)::integer as returned_stock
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
              join public.production_order_stages s on s.order_id = b.order_id and s.stage_code = wa.stage_code
             where b.order_id = o.id
               and s.seq = (select max(s3.seq) from public.production_order_stages s3 where s3.order_id = o.id)
           ) fq2,
           (select coalesce(sum(d.quantity), 0)::integer as delivered
              from public.deliveries d where d.order_id = o.id
           ) dq2
  ) rq on true;

-- Variant-level accepted quantities from the actual final-stage receipts.
-- The bundles table status is open/in_progress/done; it never uses "finished".
create or replace view public.v_ui_delivery_ready
with (security_invoker = true)
as
select b.order_id,
       b.color,
       b.color as colour,
       b.size,
       coalesce(sum(wr.accepted), 0)::integer as ready_quantity
  from public.bundles b
  join public.work_assignments wa on wa.bundle_id = b.id
  join public.work_receipts wr on wr.assignment_id = wa.id
  join public.production_order_stages st
    on st.order_id = b.order_id and st.stage_code = wa.stage_code
 where b.status <> 'cancelled'
   and st.seq = (
     select max(s.seq) from public.production_order_stages s where s.order_id = b.order_id
   )
 group by b.order_id, b.color, b.size;

revoke all on public.v_ui_delivery_ready from public, anon;
grant select on public.v_ui_delivery_ready to authenticated, service_role;

-- Keep the existing costing read model but expose the real return quantity.
create or replace view public.v_ui_costing
with (security_invoker = true)
as
select order_id, code, customer, status, final, ordered, finished, delivered,
       returned, unit_price, materials, wages, shipping, direct_expenses,
       overhead, total_cost, expected_revenue, actual_revenue, expected_profit,
       actual_profit, cost_per_piece, invoiced, returned as returned_qty
  from public.fn_order_costs(date '1900-01-01', date '2999-12-31');

-- ---------------------------------------------------------------- costing
-- No arbitrary equal-per-order overhead allocation. Direct costs remain usable;
-- net profit stays NULL until the owner/accountant approves an overhead rule.
create or replace function public.fn_order_costs(p_from date, p_to date)
returns table(
  order_id uuid, code text, customer text, status text, final boolean,
  ordered integer, finished integer, delivered integer, returned integer,
  unit_price numeric, materials numeric, wages numeric, shipping numeric,
  direct_expenses numeric, overhead numeric, total_cost numeric,
  expected_revenue numeric, actual_revenue numeric, expected_profit numeric,
  actual_profit numeric, cost_per_piece numeric, invoiced numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
begin
  if not public.has_permission('account.view')
     and not public.has_permission('reports.view') then
    perform public.fn_raise('E_FORBIDDEN', 'costing requires account.view or reports.view');
  end if;

  return query
  with base as (
    select o.id, o.code, o.status, o.quantity, o.unit_price, o.order_date,
           c.name as customer_name
      from public.production_orders o
      join public.customers c on c.id = o.customer_id
     where o.status <> 'cancelled'
       and o.order_date between p_from and p_to
  ),
  fin as (
    select b.id,
           coalesce((select sum(wr.accepted)
                       from public.work_receipts wr
                       join public.work_assignments wa on wa.id = wr.assignment_id
                       join public.bundles bu on bu.id = wa.bundle_id
                       join public.production_order_stages st
                         on st.order_id = bu.order_id and st.stage_code = wa.stage_code
                      where bu.order_id = b.id
                        and st.seq = (select max(st2.seq) from public.production_order_stages st2
                                       where st2.order_id = b.id)), 0)::integer as finished,
           coalesce((select sum(d.quantity) from public.deliveries d
                      where d.order_id = b.id), 0)::integer as delivered,
           coalesce((select sum(rl.quantity)
                       from public.customer_returns cr
                       join public.customer_return_lines rl on rl.return_id = cr.id
                      where cr.order_id = b.id and cr.status = 'active'), 0)::integer as returned
      from base b
  ),
  finished_by_month as (
    select bu.order_id, date_trunc('month', wr.receipt_date)::date as month,
           sum(wr.accepted)::numeric as finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles bu on bu.id = wa.bundle_id
      join public.production_order_stages st
        on st.order_id = bu.order_id and st.stage_code = wa.stage_code
     where wr.accepted > 0
       and st.seq = (select max(st2.seq) from public.production_order_stages st2
                      where st2.order_id = bu.order_id)
     group by bu.order_id, date_trunc('month', wr.receipt_date)::date
  ),
  factory_finished_by_month as (
    select fm.month, sum(fm.finished) as total_finished
      from finished_by_month fm
     group by fm.month
  ),
  monthly_overhead as (
    select date_trunc('month', e.expense_date)::date as month,
           coalesce(sum(e.amount), 0) as total
      from public.expenses e
      join public.expense_categories ec on ec.id = e.category_id
     where e.production_order_id is null
       and e.status = 'active'
       and ec.is_overhead is true
     group by date_trunc('month', e.expense_date)::date
  ),
  overhead as (
    select fm.order_id,
           coalesce(sum(mo.total * fm.finished / nullif(ff.total_finished, 0)), 0) as total
      from finished_by_month fm
      join factory_finished_by_month ff on ff.month = fm.month
      join monthly_overhead mo on mo.month = fm.month
     group by fm.order_id
  ),
  wages as (
    select bu.order_id, coalesce(sum(wr.amount), 0) as total
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles bu on bu.id = wa.bundle_id
     group by bu.order_id
  ),
  mats as (
    select t.production_order_id as order_id,
           coalesce(sum(t.quantity * coalesce(t.unit_cost, 0)), 0) as total
      from public.inventory_transactions t
     where t.production_order_id is not null
       and t.ownership = 'factory'
       and t.direction = 'out'
     group by t.production_order_id
  ),
  direct as (
    select e.production_order_id as order_id, coalesce(sum(e.amount), 0) as total
      from public.expenses e
     where e.production_order_id is not null and e.status = 'active'
     group by e.production_order_id
  ),
  ship as (
    select p.production_order_id as order_id, coalesce(sum(p.shipping), 0) as total
      from public.purchases p
     where p.production_order_id is not null and p.status = 'active'
     group by p.production_order_id
  ),
  inv as (
    select i.order_id, coalesce(sum(i.subtotal), 0) as total
      from public.invoices i
     where i.status = 'active' and i.order_id is not null
     group by i.order_id
  )
  select b.id, b.code, b.customer_name, b.status,
         b.status = 'completed' as final,
         b.quantity as ordered,
         f.finished,
         f.delivered,
         f.returned,
         b.unit_price,
         public.fn_money(coalesce(m.total, 0)) as materials,
         public.fn_money(coalesce(w.total, 0)) as wages,
         public.fn_money(coalesce(s.total, 0)) as shipping,
         public.fn_money(coalesce(d.total, 0)) as direct_expenses,
         public.fn_money(coalesce(ov.total, 0)) as overhead,
         public.fn_money(coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
           + coalesce(d.total,0) + coalesce(ov.total,0)) as total_cost,
         public.fn_money(b.quantity * b.unit_price) as expected_revenue,
         public.fn_money(greatest(f.delivered - f.returned, 0) * b.unit_price) as actual_revenue,
         public.fn_money(b.quantity * b.unit_price - (coalesce(m.total,0) + coalesce(w.total,0)
           + coalesce(s.total,0) + coalesce(d.total,0) + coalesce(ov.total,0))) as expected_profit,
         public.fn_money(greatest(f.delivered - f.returned, 0) * b.unit_price - (coalesce(m.total,0)
           + coalesce(w.total,0) + coalesce(s.total,0) + coalesce(d.total,0) + coalesce(ov.total,0))) as actual_profit,
         case when f.finished > 0 then round((coalesce(m.total,0) + coalesce(w.total,0)
           + coalesce(s.total,0) + coalesce(d.total,0) + coalesce(ov.total,0)) / f.finished, 2) end as cost_per_piece,
         public.fn_money(coalesce(v.total, 0)) as invoiced
    from base b
    join fin f on f.id = b.id
    left join wages w on w.order_id = b.id
    left join mats m on m.order_id = b.id
    left join direct d on d.order_id = b.id
    left join ship s on s.order_id = b.id
    left join overhead ov on ov.order_id = b.id
    left join inv v on v.order_id = b.id
   order by b.code;
end;
$function$;

revoke execute on function public.fn_order_costs(date, date) from public, anon;
grant execute on function public.fn_order_costs(date, date) to authenticated, service_role;

create or replace function public.rpc_order_cost_overhead_lines(p_order uuid)
returns table(
  expense_id uuid, expense_code text, expense_date date, description text,
  expense_month date, expense_amount numeric, order_finished integer,
  total_finished integer, allocated_amount numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
begin
  if not public.has_permission('account.view')
     and not public.has_permission('reports.view') then
    perform public.fn_raise('E_FORBIDDEN', 'costing requires account.view or reports.view');
  end if;
  if not exists (select 1 from public.production_orders where id = p_order) then
    perform public.fn_raise('E_NOT_FOUND', 'production order not found');
  end if;

  return query
  with finished_by_month as (
    select bu.order_id, date_trunc('month', wr.receipt_date)::date as month,
           sum(wr.accepted)::numeric as finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles bu on bu.id = wa.bundle_id
      join public.production_order_stages st
        on st.order_id = bu.order_id and st.stage_code = wa.stage_code
     where wr.accepted > 0
       and st.seq = (select max(st2.seq) from public.production_order_stages st2
                      where st2.order_id = bu.order_id)
     group by bu.order_id, date_trunc('month', wr.receipt_date)::date
  ),
  factory_finished_by_month as (
    select fm.month, sum(fm.finished)::integer as total_finished
      from finished_by_month fm
     group by fm.month
  )
  select e.id, e.code, e.expense_date, e.description,
         date_trunc('month', e.expense_date)::date as expense_month,
         e.amount, fm.finished::integer, ff.total_finished,
         (e.amount * fm.finished / nullif(ff.total_finished, 0))::numeric as allocated_amount
    from finished_by_month fm
    join factory_finished_by_month ff on ff.month = fm.month
    join public.expenses e
      on date_trunc('month', e.expense_date)::date = fm.month
    join public.expense_categories ec on ec.id = e.category_id
   where fm.order_id = p_order
     and e.production_order_id is null
     and e.status = 'active'
     and ec.is_overhead is true
   order by e.expense_date, e.code;
end;
$function$;

revoke execute on function public.rpc_order_cost_overhead_lines(uuid) from public, anon;
grant execute on function public.rpc_order_cost_overhead_lines(uuid) to authenticated, service_role;

commit;
