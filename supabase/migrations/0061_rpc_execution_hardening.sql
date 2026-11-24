-- 0061 — close the public RPC execution surface and enforce read permissions.
--
-- The public schema intentionally has no USAGE for anon. PostgreSQL's default
-- PUBLIC EXECUTE still made Supabase's advisor report these SECURITY DEFINER
-- routines as publicly callable. This migration removes inherited/direct
-- execution from PUBLIC, anon and authenticated, then re-opens only the RPC
-- contract for authenticated users. Internal fn_* helpers remain owner-only.
--
-- Every RPC must enforce its own permission or be an explicit self-service
-- endpoint. The five historical read RPCs below lacked that check.

begin;

-- 1) Keep the exposed schema resolvable only by authenticated users and the
-- trusted backend. Supabase production already has anon USAGE revoked; enforce
-- the same invariant in fresh/test deployments as well.
revoke usage on schema public from public, anon;
grant usage on schema public to authenticated, service_role;

-- Remove default/inherited execution from every public-schema function.
revoke execute on all functions in schema public from public, anon, authenticated;

-- Keep trusted server-side administration compatible. service_role is a
-- privileged backend identity and is never exposed to the browser.
grant execute on all functions in schema public to service_role;

-- RLS policies and security-invoker views call this helper as the signed-in user.
grant execute on function public.has_permission(text) to authenticated;

-- 2) Harden the read RPCs that previously returned company-wide data without
-- checking the caller's permission.
create or replace function public.rpc_alerts()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
declare
  v_out jsonb;
begin
  perform public.fn_require('reports.view');

  with late_stages as (
    select o.code, st.name_ar as stage, o.quantity as ordered,
           coalesce(sum(wr.accepted), 0)::integer as accepted,
           st.due_date, o.id as order_id, st.stage_code,
           (current_date - st.due_date) as days_late
      from public.production_order_stages st
      join public.production_orders o on o.id = st.order_id
      left join public.work_assignments wa
             on wa.stage_code = st.stage_code
            and wa.bundle_id in (select id from public.bundles where order_id = o.id)
      left join public.work_receipts wr on wr.assignment_id = wa.id
     where o.status = 'open'
       and st.due_date is not null
       and st.due_date < current_date
     group by o.code, st.name_ar, o.quantity, st.due_date, o.id, st.stage_code
    having coalesce(sum(wr.accepted), 0) < o.quantity
  ),
  late_orders as (
    select o.code, o.due_date, (current_date - o.due_date) as days_late,
           o.id as order_id
      from public.production_orders o
     where o.status = 'open'
       and o.due_date is not null
       and o.due_date < current_date
  ),
  estimates as (
    select o.code, o.id as order_id,
           o.quantity - coalesce((
             select sum(wr.accepted)
               from public.work_receipts wr
               join public.work_assignments wa on wa.id = wr.assignment_id
               join public.bundles bu on bu.id = wa.bundle_id
               join public.production_order_stages s2
                 on s2.order_id = bu.order_id and s2.stage_code = wa.stage_code
              where bu.order_id = o.id
                and s2.seq = (
                  select max(seq) from public.production_order_stages
                   where order_id = o.id
                )
           ), 0)::integer as remaining,
           (select s3.name_ar from public.production_order_stages s3
             where s3.order_id = o.id order by s3.seq desc limit 1) as last_stage,
           0::numeric as per_day,
           null::date as estimated_finish
      from public.production_orders o
     where o.status = 'open'
  ),
  low_supplies as (
    select s.code, s.name, s.quantity, s.base_unit, s.min_quantity
      from public.v_supply_stock s
     where s.low
  ),
  held as (
    select b.op_code, o.code as order_code
      from public.bundles b
      join public.production_orders o on o.id = b.order_id
     where b.status = 'held'
  )
  select jsonb_build_object(
    'today', current_date,
    'late_orders', coalesce((select jsonb_agg(to_jsonb(x) order by x.days_late desc)
                               from late_orders x), '[]'::jsonb),
    'late_stages', coalesce((select jsonb_agg(to_jsonb(x) order by x.days_late desc)
                               from late_stages x), '[]'::jsonb),
    'stages_due_soon', '[]'::jsonb,
    'estimates', coalesce((select jsonb_agg(to_jsonb(x) order by x.code)
                             from estimates x), '[]'::jsonb),
    'low_supplies', coalesce((select jsonb_agg(to_jsonb(x) order by x.name)
                                from low_supplies x), '[]'::jsonb),
    'held_bundles', coalesce((select jsonb_agg(to_jsonb(x)) from held x), '[]'::jsonb)
  ) into v_out;

  return v_out;
end;
$function$;

create or replace function public.rpc_bundle_lookup(p_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
declare
  v_out jsonb;
begin
  perform public.fn_require('production.assignment.create');

  select jsonb_build_object(
           'bundle', jsonb_build_object(
             'id', b.id, 'op_code', b.op_code, 'quantity', b.quantity,
             'color', b.color, 'status', b.status,
             'order_id', o.id, 'order_code', o.code, 'model', o.model,
             'customer', c.name),
           'stages', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'stage_code', s.stage_code, 'name_ar', s.name_ar,
                      'seq', s.seq, 'rate', s.rate) order by s.seq)
               from public.production_order_stages s where s.order_id = o.id
           ), '[]'::jsonb))
    into v_out
    from public.bundles b
    join public.production_orders o on o.id = b.order_id
    join public.customers c on c.id = o.customer_id
   where b.op_code = p_code;

  if v_out is null then
    perform public.fn_raise('E_NOT_FOUND', 'code ' || p_code || ' not found');
  end if;

  return v_out;
end;
$function$;

create or replace function public.rpc_customer_supply_stock()
returns table(
  customer_id uuid, customer text, item_id uuid, code text,
  name text, base_unit text, quantity numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
begin
  perform public.fn_require('inventory.view');
  return query
    select t.customer_id, c.name, i.id, i.code, i.name, i.base_unit,
           sum(case when t.direction = 'in' then t.quantity else -t.quantity end)
      from public.inventory_transactions t
      join public.items i on i.id = t.item_id
      join public.customers c on c.id = t.customer_id
     where t.ownership = 'customer'
     group by t.customer_id, c.name, i.id, i.code, i.name, i.base_unit
    having sum(case when t.direction = 'in' then t.quantity else -t.quantity end) <> 0
     order by c.name, i.name;
end;
$function$;

create or replace function public.rpc_list_workers()
returns table(id uuid, code text, full_name text)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
begin
  perform public.fn_require('production.assignment.create');
  return query
    select e.id, e.code, e.full_name
      from public.employees e
     where e.status = 'active'
     order by e.full_name;
end;
$function$;

create or replace function public.rpc_open_work(p_status text default null)
returns table(
  assignment_id uuid, bundle_code text, stage_code text, employee text,
  employee_id uuid, quantity integer, rate numeric,
  assigned_at timestamptz, status text, order_code text
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
begin
  perform public.fn_require('production.assignment.create');
  return query
    select wa.id, b.op_code, wa.stage_code, e.full_name, wa.employee_id,
           wa.quantity, wa.rate, wa.assigned_at, wa.status, o.code
      from public.work_assignments wa
      join public.bundles b on b.id = wa.bundle_id
      join public.production_orders o on o.id = b.order_id
      join public.employees e on e.id = wa.employee_id
     where (p_status is null or wa.status = p_status)
     order by wa.assigned_at desc;
end;
$function$;


-- Cost data is sensitive. The costing view calls this function, so keep the
-- function executable for authenticated users but return rows only to finance
-- or reporting roles. Hiding a tab is not an authorization boundary.
create or replace function public.fn_order_costs(p_from date, p_to date)
returns table(
  order_id uuid, code text, customer text, status text, final boolean,
  ordered integer, finished integer, delivered integer, returned integer,
  unit_price numeric, materials numeric, wages numeric, shipping numeric,
  direct_expenses numeric, overhead numeric, total_cost numeric,
  expected_revenue numeric, actual_revenue numeric, expected_profit numeric,
  actual_profit numeric, cost_per_piece numeric, invoiced numeric
)
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  with base as (
    select o.id, o.code, o.status, o.quantity, o.unit_price, o.order_date,
           o.closed_at, c.name as customer_name
      from public.production_orders o
      join public.customers c on c.id = o.customer_id
     where o.status <> 'cancelled'
       and o.order_date between p_from and p_to
       and (public.has_permission('account.view') or public.has_permission('reports.view'))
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
                        and st.seq = (select max(seq) from public.production_order_stages
                                       where order_id = b.id)), 0)::integer as finished,
           coalesce((select sum(d.quantity) from public.deliveries d
                      where d.order_id = b.id), 0)::integer as delivered
      from base b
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
  ),
  overhead_total as (
    select coalesce(sum(e.amount), 0) as total,
           (select count(*) from base) as order_count
      from public.expenses e
      join public.expense_categories ec on ec.id = e.category_id
     where ec.is_overhead
       and e.production_order_id is null
       and e.status = 'active'
       and e.expense_date between p_from and p_to
  )
  select b.id, b.code, b.customer_name, b.status,
         b.status = 'completed' as final,
         b.quantity as ordered,
         f.finished,
         f.delivered,
         0 as returned,
         b.unit_price,
         public.fn_money(coalesce(m.total, 0)) as materials,
         public.fn_money(coalesce(w.total, 0)) as wages,
         public.fn_money(coalesce(s.total, 0)) as shipping,
         public.fn_money(coalesce(d.total, 0)) as direct_expenses,
         public.fn_money(case when o.order_count > 0 then o.total / o.order_count else 0 end) as overhead,
         public.fn_money(coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
           + coalesce(d.total,0) + case when o.order_count > 0 then o.total / o.order_count else 0 end) as total_cost,
         public.fn_money(b.quantity * b.unit_price) as expected_revenue,
         public.fn_money(case when b.status = 'completed' then f.finished * b.unit_price else 0 end) as actual_revenue,
         public.fn_money(b.quantity * b.unit_price - (coalesce(m.total,0) + coalesce(w.total,0)
           + coalesce(s.total,0) + coalesce(d.total,0)
           + case when o.order_count > 0 then o.total / o.order_count else 0 end)) as expected_profit,
         public.fn_money(case when b.status = 'completed' then f.finished * b.unit_price else 0 end
           - (coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0) + coalesce(d.total,0)
           + case when o.order_count > 0 then o.total / o.order_count else 0 end)) as actual_profit,
         case when f.finished > 0 then round((coalesce(m.total,0) + coalesce(w.total,0)
           + coalesce(s.total,0) + coalesce(d.total,0)
           + case when o.order_count > 0 then o.total / o.order_count else 0 end) / f.finished, 2) end as cost_per_piece,
         public.fn_money(coalesce(v.total, 0)) as invoiced
    from base b
    join fin f on f.id = b.id
    cross join overhead_total o
    left join wages w on w.order_id = b.id
    left join mats m on m.order_id = b.id
    left join direct d on d.order_id = b.id
    left join ship s on s.order_id = b.id
    left join inv v on v.order_id = b.id
   order by b.code;
$function$;

grant execute on function public.fn_order_costs(date, date) to authenticated;

-- 3) Pin the remaining internal fn_* helpers that still had a mutable path.
do $$
declare
  f record;
begin
  for f in
    select p.oid::regprocedure as signature
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.prokind = 'f'
       and left(p.proname, 3) = 'fn_'
       and not exists (
         select 1 from unnest(coalesce(p.proconfig, array[]::text[])) cfg
          where cfg like 'search_path=%'
       )
  loop
    execute format('alter function %s set search_path = public, pg_temp', f.signature);
  end loop;
end;
$$;

-- 4) Grant only the RPC surface to authenticated users. Internal fn_* helpers
-- (fn_audit, fn_remember, fn_require, etc.) stay non-callable through
-- PostgREST. fn_order_costs is the sole explicit helper exception: it is guarded
-- internally by account.view/reports.view because v_ui_costing calls it. Each
-- RPC either checks fn_require or is an identity-scoped
-- self-service endpoint (rpc_my_work, rpc_my_pay, rpc_my_permissions,
-- rpc_update_profile, rpc_log_app_error).
do $$
declare
  f record;
begin
  for f in
    select p.oid::regprocedure as signature
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.prokind = 'f'
       and left(p.proname, 4) = 'rpc_'
  loop
    execute format('grant execute on function %s to authenticated', f.signature);
  end loop;
end;
$$;

-- Storage validates size and MIME type at the service boundary, not only in JS.
do $$
begin
  if to_regclass('storage.buckets') is not null then
    update storage.buckets
       set file_size_limit = 6291456,
           allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp']
     where id = 'order-models';
  end if;
end;
$$;

-- Future functions created by the migration owner must not inherit PUBLIC EXECUTE.
alter default privileges for role postgres in schema public
  revoke execute on functions from public;

commit;
