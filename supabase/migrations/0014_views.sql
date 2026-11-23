-- =============================================================================
-- 0014 — Views the client reads directly
--
-- These exist so the UI never has to aggregate: one select returns exactly the
-- columns a screen renders.
-- =============================================================================

create or replace view public.v_order_quantities as
  select
    o.id            as order_id,
    o.code,
    o.customer_id,
    o.model,
    o.status,
    o.due_date,
    o.quantity      as ordered_qty,
    coalesce((select sum(b.quantity) from public.bundles b where b.order_id = o.id), 0)::integer
                    as cut_qty,
    coalesce((select count(*) from public.bundles b where b.order_id = o.id), 0)::integer
                    as bundle_count
  from public.production_orders o;

create or replace view public.v_order_stage_progress as
  select
    o.id as order_id,
    st.stage_code,
    st.seq,
    st.name_ar,
    st.due_date,
    coalesce((select sum(b.quantity) from public.bundles b where b.order_id = o.id), 0)::integer
      as cut_qty,
    coalesce(sum(wr.accepted), 0)::integer as accepted,
    coalesce(sum(wr.rejected), 0)::integer as rejected,
    coalesce(sum(case when wa.status = 'open' then wa.quantity else 0 end), 0)::integer
      as in_progress,
    case
      when coalesce((select sum(b.quantity) from public.bundles b where b.order_id = o.id), 0) > 0
      then round(100.0 * coalesce(sum(wr.accepted), 0)
                 / (select sum(b.quantity) from public.bundles b where b.order_id = o.id), 1)
      else 0
    end as pct
  from public.production_orders o
  join public.production_order_stages st on st.order_id = o.id
  left join public.work_assignments wa
         on wa.stage_code = st.stage_code
        and wa.bundle_id in (select id from public.bundles where order_id = o.id)
  left join public.work_receipts wr on wr.assignment_id = wa.id
  group by o.id, st.stage_code, st.seq, st.name_ar, st.due_date;

create or replace view public.v_worker_balances as
  select
    e.id   as employee_id,
    e.code,
    e.full_name,
    e.status,
    public.fn_money(coalesce(sum(wr.amount), 0)) as earnings_total,
    public.fn_money(coalesce(sum(wr.amount), 0)
                    - coalesce((select sum(wp.amount) from public.worker_payments wp
                                 where wp.employee_id = e.id), 0)) as balance
  from public.employees e
  left join public.work_assignments wa on wa.employee_id = e.id
  left join public.work_receipts wr on wr.assignment_id = wa.id
  group by e.id, e.code, e.full_name, e.status;

create or replace view public.v_machine_summary as
  select
    m.id as machine_id,
    m.code,
    m.name,
    m.kind,
    m.location,
    m.is_active,
    coalesce(count(mm.id), 0)::integer as maintenance_count,
    public.fn_money(coalesce(sum(mm.cost), 0)) as maintenance_cost,
    max(mm.maintenance_date) as last_maintenance
  from public.machines m
  left join public.machine_maintenance mm on mm.machine_id = m.id
  group by m.id, m.code, m.name, m.kind, m.location, m.is_active;

create or replace view public.v_template_stage_rates as
  select template_id, stage_code, rate
  from public.workflow_template_stages;
