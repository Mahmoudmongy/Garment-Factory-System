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

-- 1) Remove default/inherited execution from every public-schema function.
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
       and p.proname like 'fn\_%' escape '\\'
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
-- (fn_audit, fn_remember, fn_order_costs, fn_require, etc.) stay non-callable
-- through PostgREST. Each RPC either checks fn_require or is an identity-scoped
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
       and p.proname like 'rpc\_%' escape '\\'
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
