-- =============================================================================
-- 0018 — UI read models
--
-- The screens read a handful of shapes that are wider than any single table:
-- an order row carries its customer name, its delivered count and its price;
-- a worker row carries what is still owed. Computing those in the browser would
-- mean several round trips per screen, so they are views.
--
-- Each view exposes the new column name and the legacy alias side by side
-- (unit_price / piece_price, model / model_name …). That keeps the existing
-- screens working while new code uses the canonical names, with no duplicated
-- logic: both names read the same expression.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Orders, as the list and detail screens read them.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_orders cascade;
create or replace view public.v_ui_orders as
  select
    o.id,
    o.code,
    o.customer_id,
    c.name                                as customer_name,
    c.name                                as customer,
    o.model,
    o.model                               as model_name,
    o.unit_price,
    o.unit_price                          as piece_price,
    o.quantity,
    o.order_date,
    o.due_date,
    o.status,
    o.notes,
    o.template_id,
    coalesce(dq.delivered, 0)             as delivered_quantity,
    coalesce(dq.delivered, 0)             as delivered,
    coalesce(fq.finished, 0)              as finished_quantity,
    coalesce(cq.cut, 0)                   as cut_quantity,
    coalesce(bq.bundles, 0)               as bundle_count,
    /* نسبة الاتقص من الكمية المطلوبة — الشاشة بتعرضها في عمود التقدم. */
    case when o.quantity > 0
         then round(coalesce(cq.cut, 0)::numeric / o.quantity * 100)::integer
         else 0 end                       as cut_percent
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
    join public.bundles bu on bu.id = wa.bundle_id
    join public.production_order_stages st
         on st.order_id = bu.order_id and st.stage_code = wa.stage_code
    where bu.order_id = o.id
      and st.seq = (select max(seq) from public.production_order_stages where order_id = o.id)
  ) fq on true;

-- -----------------------------------------------------------------------------
-- The stage plan of each order, with progress against it.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_order_stages cascade;
create or replace view public.v_ui_order_stages as
  select
    s.order_id,
    s.stage_code,
    s.seq,
    s.name_ar,
    s.name_ar                             as stage_name,
    s.rate,
    s.depends_on,
    s.due_date,
    coalesce(r.accepted, 0)               as accepted,
    coalesce(r.rejected, 0)               as rejected,
    coalesce(r.rework, 0)                 as rework,
    coalesce(w.in_progress, 0)            as in_progress
  from public.production_order_stages s
  left join lateral (
    select sum(wr.accepted)::integer as accepted,
           sum(wr.rejected)::integer as rejected,
           sum(wr.rework)::integer   as rework
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles bu on bu.id = wa.bundle_id
    where bu.order_id = s.order_id and wa.stage_code = s.stage_code
  ) r on true
  left join lateral (
    select sum(wa.quantity)::integer as in_progress
    from public.work_assignments wa
    join public.bundles bu on bu.id = wa.bundle_id
    where bu.order_id = s.order_id and wa.stage_code = s.stage_code
      and wa.status = 'open'
  ) w on true;

-- -----------------------------------------------------------------------------
-- Bundles with the context the foreman screens show.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_bundles cascade;
create or replace view public.v_ui_bundles as
  select
    b.id,
    b.order_id,
    b.op_code,
    b.op_code                            as code,
    b.quantity,
    b.color,
    b.status,
    b.created_at,
    o.code                               as order_code,
    o.model,
    c.name                               as customer_name,
    coalesce(cur.stage_code, first_stage.stage_code) as current_stage,
    coalesce(cur.name_ar, first_stage.name_ar)       as current_stage_name,
    exists (select 1 from public.work_assignments wa
             where wa.bundle_id = b.id and wa.status = 'open') as assigned
  from public.bundles b
  join public.production_orders o on o.id = b.order_id
  join public.customers c on c.id = o.customer_id
  left join lateral (
    select s.stage_code, s.name_ar
    from public.production_order_stages s
    where s.order_id = b.order_id
      and not exists (
        select 1 from public.work_receipts wr
        join public.work_assignments wa on wa.id = wr.assignment_id
        where wa.bundle_id = b.id and wa.stage_code = s.stage_code
          and wr.accepted > 0)
    order by s.seq
    limit 1
  ) cur on true
  left join lateral (
    select s.stage_code, s.name_ar
    from public.production_order_stages s
    where s.order_id = b.order_id order by s.seq limit 1
  ) first_stage on true;

-- -----------------------------------------------------------------------------
-- Workers with earnings and what is still owed to them.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_workers cascade;
create or replace view public.v_ui_workers as
  select
    e.id,
    e.code,
    e.full_name,
    e.full_name                          as name,
    e.job_title,
    e.department,
    e.phone,
    e.phone2,
    e.start_date,
    e.status,
    /* الشاشات القديمة بتفلتر على kind = 'worker' و is_active، والجدول مالوش
       العمودين دول. بنشتقهم من status عشان الشاشات تفضل زي ما هي. */
    'worker'::text                       as kind,
    (e.status = 'active')                as is_active,
    e.craft_stages,
    coalesce(w.earned, 0)                as earnings_total,
    coalesce(w.earned, 0) - coalesce(p.paid, 0) as remaining_due,
    coalesce(w.earned, 0) - coalesce(p.paid, 0) as balance,
    coalesce(w.accepted, 0)              as accepted_total,
    coalesce(w.rejected, 0)              as rejected_total,
    coalesce(w.earned, 0)                as earned_total,
    coalesce(p.paid, 0)                  as paid_total
  from public.employees e
  left join lateral (
    select sum(wr.amount)::numeric as earned,
           sum(wr.accepted)::integer as accepted,
           sum(wr.rejected)::integer as rejected
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.employee_id = e.id
  ) w on true
  left join lateral (
    select sum(wp.amount)::numeric as paid
    from public.worker_payments wp where wp.employee_id = e.id
  ) p on true;

-- -----------------------------------------------------------------------------
-- Customers with their receivables.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_customers cascade;
create or replace view public.v_ui_customers as
  select
    c.id,
    c.code,
    c.name,
    c.op_letter,
    c.op_letter                          as operating_letter,
    c.phone,
    c.address,
    c.notes,
    c.is_active,
    c.created_at,
    coalesce(b.invoiced_total, 0)        as invoiced,
    coalesce(b.invoiced_total, 0)        as invoiced_total,
    coalesce(b.payments_total, 0)        as paid,
    coalesce(b.payments_total, 0)        as paid_total,
    coalesce(b.outstanding_balance, 0)   as outstanding,
    coalesce(b.outstanding_balance, 0)   as outstanding_total,
    coalesce(b.unallocated_advance, 0)   as advance,
    coalesce(o.open_orders, 0)           as open_orders
  from public.customers c
  left join public.v_customer_balances b on b.customer_id = c.id
  left join lateral (
    select count(*)::integer as open_orders
    from public.production_orders po
    where po.customer_id = c.id and po.status = 'open'
  ) o on true;

-- -----------------------------------------------------------------------------
-- Accounts, with the alias the screens use.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_accounts cascade;
create or replace view public.v_ui_accounts as
  select
    a.account_id,
    a.account_id                         as id,
    a.code,
    a.name,
    a.account_type,
    a.account_type                       as kind,
    a.opening_balance,
    a.current_balance,
    a.current_balance                    as balance,
    a.transaction_count
  from public.v_account_balances a;

-- -----------------------------------------------------------------------------
-- Expenses with the category name joined in. The table stores category_id; the
-- screens label rows and filter by the Arabic name, so the join belongs here
-- rather than in every caller.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_expenses cascade;
create or replace view public.v_ui_expenses as
  select
    e.id,
    e.code,
    e.category_id,
    ec.name_ar                            as category,
    e.account_id,
    e.amount,
    e.expense_date,
    e.description,
    e.production_order_id                 as order_id,
    e.production_order_id,
    e.machine_id,
    e.status,
    e.created_at
  from public.expenses e
  left join public.expense_categories ec on ec.id = e.category_id;

-- -----------------------------------------------------------------------------
-- Supply stock, as the warehouse screen reads it.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_stock cascade;
create or replace view public.v_ui_stock as
  select
    s.item_id,
    s.code,
    s.name,
    s.category,
    s.base_unit,
    s.base_unit                          as unit,
    s.quantity,
    s.last_cost,
    s.min_quantity,
    s.low,
    public.fn_money(s.quantity * coalesce(s.last_cost, 0)) as value
  from public.v_supply_stock s;

-- -----------------------------------------------------------------------------
-- Customer-owned fabric balances.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_fabric cascade;
create or replace view public.v_ui_fabric as
  select
    t.customer_id,
    c.name                               as customer_name,
    t.item_id,
    i.code,
    i.name                               as item_name,
    i.base_unit,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as quantity,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as meters
  from public.inventory_transactions t
  join public.customers c on c.id = t.customer_id
  join public.items i on i.id = t.item_id
  where t.ownership = 'customer'
  group by t.customer_id, c.name, t.item_id, i.code, i.name, i.base_unit
  having sum(case when t.direction = 'in' then t.quantity else -t.quantity end) <> 0;

-- -----------------------------------------------------------------------------
-- Per-order costing, straight from the one function that defines the formulas.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_costing cascade;
create or replace view public.v_ui_costing as
  select
    order_id, code, customer, status, final,
    ordered, finished, delivered, returned,
    unit_price, materials, wages, shipping, direct_expenses, overhead,
    total_cost, expected_revenue, actual_revenue,
    expected_profit, actual_profit, cost_per_piece, invoiced,
    0 as returned_qty
  from public.fn_order_costs('1900-01-01'::date, '2999-12-31'::date);
