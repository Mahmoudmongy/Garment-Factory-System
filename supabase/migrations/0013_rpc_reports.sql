-- =============================================================================
-- 0013 — RPC: reports and analytics
--
-- One entry point, twelve kinds, matching the reference column-for-column.
-- Formulas were confirmed against live output, not inferred:
--
--   total_cost      = materials + wages + shipping + direct_expenses + overhead
--   expected_revenue = ordered * unit_price
--   actual_revenue   = finished * unit_price        (only when the order is final)
--   expected_profit  = expected_revenue - total_cost
--   actual_profit    = actual_revenue  - total_cost
--   cost_per_piece   = total_cost / finished        (null when finished = 0)
--
-- Period is capped at 400 days, server-side, exactly as the reference does.
-- =============================================================================

create or replace function public.fn_report_guard(p_from date, p_to date)
returns void
language plpgsql
immutable
as $$
begin
  if p_from is null or p_to is null then
    perform public.fn_raise('E_REQUIRED', 'pick the period');
  end if;
  if p_to < p_from then
    perform public.fn_raise('E_INVALID', 'the period is wrong');
  end if;
  if p_to - p_from > 400 then
    perform public.fn_raise('E_PERIOD_TOO_LONG', 'period is limited to about one year');
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- Per-order cost components. Kept as a function so profitability and analytics
-- cannot drift apart.
-- -----------------------------------------------------------------------------
create or replace function public.fn_order_costs(p_from date, p_to date)
returns table (
  order_id        uuid,
  code            text,
  customer        text,
  status          text,
  final           boolean,
  ordered         integer,
  finished        integer,
  delivered       integer,
  returned        integer,
  unit_price      numeric,
  materials       numeric,
  wages           numeric,
  shipping        numeric,
  direct_expenses numeric,
  overhead        numeric,
  total_cost      numeric,
  expected_revenue numeric,
  actual_revenue  numeric,
  expected_profit numeric,
  actual_profit   numeric,
  cost_per_piece  numeric,
  invoiced        numeric
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  with base as (
    select o.id, o.code, o.status, o.quantity, o.unit_price, o.order_date,
           o.closed_at, c.name as customer_name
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
    -- factory-wide expenses spread over every open-or-closed order in the period
    select coalesce(sum(e.amount), 0) as total,
           (select count(*) from base) as order_count
    from public.expenses e
    join public.expense_categories ec on ec.id = e.category_id
    where ec.is_overhead
      and e.production_order_id is null
      and e.status = 'active'
      and e.expense_date between p_from and p_to
  )
  select
    b.id,
    b.code,
    b.customer_name,
    b.status,
    b.status = 'completed'                       as final,
    b.quantity                                   as ordered,
    f.finished,
    f.delivered,
    0                                            as returned,
    b.unit_price,
    public.fn_money(coalesce(m.total, 0))        as materials,
    public.fn_money(coalesce(w.total, 0))        as wages,
    public.fn_money(coalesce(s.total, 0))        as shipping,
    public.fn_money(coalesce(d.total, 0))        as direct_expenses,
    public.fn_money(case when o.order_count > 0
                         then o.total / o.order_count else 0 end) as overhead,
    public.fn_money(coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
                    + coalesce(d.total,0)
                    + case when o.order_count > 0 then o.total / o.order_count else 0 end) as total_cost,
    public.fn_money(b.quantity * b.unit_price)   as expected_revenue,
    public.fn_money(case when b.status = 'completed' then f.finished * b.unit_price else 0 end)
                                                 as actual_revenue,
    public.fn_money(b.quantity * b.unit_price
                    - (coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
                       + coalesce(d.total,0)
                       + case when o.order_count > 0 then o.total / o.order_count else 0 end))
                                                 as expected_profit,
    public.fn_money(case when b.status = 'completed' then f.finished * b.unit_price else 0 end
                    - (coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
                       + coalesce(d.total,0)
                       + case when o.order_count > 0 then o.total / o.order_count else 0 end))
                                                 as actual_profit,
    case when f.finished > 0
         then round((coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
                     + coalesce(d.total,0)
                     + case when o.order_count > 0 then o.total / o.order_count else 0 end)
                    / f.finished, 2)
    end                                          as cost_per_piece,
    public.fn_money(coalesce(v.total, 0))        as invoiced
  from base b
  join fin f on f.id = b.id
  cross join overhead_total o
  left join wages  w on w.order_id = b.id
  left join mats   m on m.order_id = b.id
  left join direct d on d.order_id = b.id
  left join ship   s on s.order_id = b.id
  left join inv    v on v.order_id = b.id
  order by b.code;
$$;

-- -----------------------------------------------------------------------------
-- rpc_report(p_kind, p_from, p_to)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_report(p_kind text, p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_rows jsonb;
begin
  perform public.fn_report_guard(p_from, p_to);

  if p_kind in ('production_by_worker', 'production_by_stage', 'defects',
                'defects_by_worker', 'fabric_usage', 'orders')
     or p_kind = 'profitability' then
    perform public.fn_require('reports.view');
  elsif p_kind in ('customer_payments', 'customer_balances') then
    perform public.fn_require('reports.view');
    perform public.fn_require('customer.financial.view');
  elsif p_kind = 'expenses' then
    perform public.fn_require('expense.view');
  elsif p_kind = 'payroll' then
    perform public.fn_require('worker.payroll.view');
  elsif p_kind = 'cash' then
    perform public.fn_require('account.view');
  else
    perform public.fn_raise('E_INVALID', 'unknown report kind');
  end if;

  if p_kind = 'production_by_worker' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.code), '[]'::jsonb) into v_rows
    from (
      select e.code, e.full_name as name, e.id as employee_id,
             coalesce(sum(wr.accepted), 0)::integer as accepted,
             coalesce(sum(wr.rejected), 0)::integer as rejected,
             coalesce(sum(wr.rework), 0)::integer as rework,
             public.fn_money(coalesce(sum(wr.amount), 0)) as amount
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.employees e on e.id = wa.employee_id
      where wr.receipt_date between p_from and p_to
      group by e.id, e.code, e.full_name
    ) r;

  elsif p_kind = 'production_by_stage' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.seq), '[]'::jsonb) into v_rows
    from (
      select st.name_ar as stage, st.seq,
             coalesce(sum(wr.accepted), 0)::integer as accepted,
             coalesce(sum(wr.rejected), 0)::integer as rejected,
             coalesce(sum(wr.rework), 0)::integer as rework
      from public.production_order_stages st
      left join public.work_assignments wa
             on wa.stage_code = st.stage_code
            and wa.bundle_id in (select id from public.bundles where order_id = st.order_id)
      left join public.work_receipts wr
             on wr.assignment_id = wa.id and wr.receipt_date between p_from and p_to
      group by st.name_ar, st.seq
    ) r;

  elsif p_kind = 'defects' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.rejected desc), '[]'::jsonb) into v_rows
    from (
      select st.name_ar as stage, rr.name_ar as reason,
             sum(wrr.qty)::integer as rejected
      from public.work_receipt_rejects wrr
      join public.work_receipts wr on wr.id = wrr.receipt_id
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.reject_reasons rr on rr.code = wrr.reason_code
      join public.bundles bu on bu.id = wa.bundle_id
      join public.production_order_stages st
           on st.order_id = bu.order_id and st.stage_code = wa.stage_code
      where wr.receipt_date between p_from and p_to
      group by st.name_ar, rr.name_ar
    ) r;

  elsif p_kind = 'defects_by_worker' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.rejected desc), '[]'::jsonb) into v_rows
    from (
      select e.code as worker_code, e.full_name as worker, rr.name_ar as reason,
             sum(wrr.qty)::integer as rejected
      from public.work_receipt_rejects wrr
      join public.work_receipts wr on wr.id = wrr.receipt_id
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.employees e on e.id = wa.employee_id
      join public.reject_reasons rr on rr.code = wrr.reason_code
      where wr.receipt_date between p_from and p_to
      group by e.code, e.full_name, rr.name_ar
    ) r;

  elsif p_kind = 'fabric_usage' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.order_code), '[]'::jsonb) into v_rows
    from (
      select o.code as order_code, c.name as customer, o.model,
             coalesce((select fml2.color from public.fabric_movement_lines fml2
                        where fml2.production_order_id = o.id and fml2.color is not null
                        limit 1), '—') as color,
             public.fn_money(sum(t.quantity)) as meters,
             coalesce((select count(*) from public.bundles b where b.order_id = o.id), 0)::integer
               as pieces,
             case when coalesce((select count(*) from public.bundles b where b.order_id = o.id), 0) > 0
                  then round(sum(t.quantity) /
                       (select count(*) from public.bundles b where b.order_id = o.id), 3)
             end as meters_per_piece,
             0 as customer_returned,
             (select public.fn_on_hand(x.item_id, 'customer', o.customer_id)
                from public.inventory_transactions x
               where x.production_order_id = o.id and x.ownership = 'customer'
               limit 1) as customer_remaining,
             o.id as order_id
      from public.inventory_transactions t
      join public.production_orders o on o.id = t.production_order_id
      join public.customers c on c.id = o.customer_id
      where t.ownership = 'customer'
        and t.direction = 'out'
        and t.transaction_date between p_from and p_to
      group by o.id, o.code, c.name, o.model, o.customer_id
    ) r;

  elsif p_kind = 'orders' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.code), '[]'::jsonb) into v_rows
    from (
      select o.code, c.name as customer, o.model, o.status,
             o.order_date, o.due_date,
             o.quantity as ordered,
             coalesce((select sum(b.quantity) from public.bundles b where b.order_id = o.id), 0)::integer
               as cut,
             coalesce((select sum(wr.accepted)
                         from public.work_receipts wr
                         join public.work_assignments wa on wa.id = wr.assignment_id
                         join public.bundles bu on bu.id = wa.bundle_id
                         join public.production_order_stages st
                              on st.order_id = bu.order_id and st.stage_code = wa.stage_code
                        where bu.order_id = o.id
                          and st.seq = (select max(seq) from public.production_order_stages
                                         where order_id = o.id)), 0)::integer as finished,
             coalesce((select sum(d.quantity) from public.deliveries d
                        where d.order_id = o.id), 0)::integer as delivered,
             0 as returned,
             o.id as order_id
      from public.production_orders o
      join public.customers c on c.id = o.customer_id
      where o.order_date between p_from and p_to
    ) r;

  elsif p_kind = 'profitability' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.code), '[]'::jsonb) into v_rows
    from public.fn_order_costs(p_from, p_to) r;

  elsif p_kind = 'customer_payments' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.date desc, r.code), '[]'::jsonb) into v_rows
    from (
      select p.payment_date as date, p.code, c.name as customer,
             coalesce(p.method_code, '—') as method,
             coalesce(p.reference_no, '—') as reference,
             public.fn_money(p.amount) as amount
      from public.customer_payments p
      join public.customers c on c.id = p.customer_id
      where p.status = 'active' and p.payment_date between p_from and p_to
    ) r;

  elsif p_kind = 'customer_balances' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.code), '[]'::jsonb) into v_rows
    from (
      select b.code, b.name as customer,
             public.fn_money(b.invoiced_total)      as invoiced,
             public.fn_money(b.payments_total)      as paid,
             public.fn_money(b.credit_notes_total)  as credit_notes,
             public.fn_money(b.unallocated_advance) as unallocated,
             public.fn_money(b.outstanding_balance) as outstanding
      from public.v_customer_balances b
    ) r;

  elsif p_kind = 'expenses' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.date desc, r.code), '[]'::jsonb) into v_rows
    from (
      select e.expense_date as date, e.code, ec.name_ar as category,
             e.description, o.code as "order", c.name as customer,
             m.name as machine, public.fn_money(e.amount) as amount
      from public.expenses e
      join public.expense_categories ec on ec.id = e.category_id
      left join public.production_orders o on o.id = e.production_order_id
      left join public.customers c on c.id = o.customer_id
      left join public.machines m on m.id = e.machine_id
      where e.status = 'active' and e.expense_date between p_from and p_to
    ) r;

  elsif p_kind = 'payroll' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.paid_at desc), '[]'::jsonb) into v_rows
    from (
      select wp.created_at as paid_at, wp.code, e.full_name as name,
             wp.period_from as "from", wp.period_to as "to",
             a.name as account,
             public.fn_money(coalesce((select sum(wr.amount)
               from public.work_receipts wr
               join public.work_assignments wa on wa.id = wr.assignment_id
              where wa.employee_id = wp.employee_id
                and wr.receipt_date between coalesce(wp.period_from, p_from)
                                        and coalesce(wp.period_to, p_to)), 0)) as earnings,
             public.fn_money(wp.amount) as net_paid
      from public.worker_payments wp
      join public.employees e on e.id = wp.employee_id
      join public.financial_accounts a on a.id = wp.account_id
      where wp.payment_date between p_from and p_to
    ) r;

  elsif p_kind = 'cash' then
    select coalesce(jsonb_agg(row_to_json(r) order by r.account), '[]'::jsonb) into v_rows
    from (
      select a.name as account, a.account_type as type,
             public.fn_money(a.opening_balance
               + coalesce(sum(case when t.transaction_date < p_from
                                    and t.direction = 'in' then t.amount
                                   when t.transaction_date < p_from
                                    and t.direction = 'out' then -t.amount end), 0)) as opening,
             public.fn_money(coalesce(sum(case when t.transaction_date between p_from and p_to
                                                and t.direction = 'in' then t.amount end), 0)) as "in",
             public.fn_money(coalesce(sum(case when t.transaction_date between p_from and p_to
                                                and t.direction = 'out' then t.amount end), 0)) as "out",
             public.fn_money(a.opening_balance
               + coalesce(sum(case when t.transaction_date <= p_to
                                    and t.direction = 'in' then t.amount
                                   when t.transaction_date <= p_to
                                    and t.direction = 'out' then -t.amount end), 0)) as closing
      from public.financial_accounts a
      left join public.financial_transactions t on t.account_id = a.id
      where a.is_active
      group by a.id, a.name, a.account_type, a.opening_balance
    ) r;
  end if;

  return coalesce(v_rows, '[]'::jsonb);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_analytics(p_from, p_to)
--
-- One call returns headline totals plus the breakdowns the dashboard renders.
-- `money` is false when the caller has no account permission, so the client
-- knows not to show the money cards.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_analytics(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_out      jsonb;
  v_money    boolean := public.has_permission('account.view');
  v_totals   jsonb;
  v_orders   jsonb;
  v_stages   jsonb;
  v_workers  jsonb;
begin
  perform public.fn_report_guard(p_from, p_to);
  perform public.fn_require('reports.view');

  select jsonb_build_object(
           'accepted', coalesce(sum(wr.accepted), 0)::integer,
           'rejected', coalesce(sum(wr.rejected), 0)::integer,
           'rework',   coalesce(sum(wr.rework), 0)::integer,
           'reject_share', case when coalesce(sum(wr.accepted + wr.rejected + wr.rework), 0) > 0
             then round(coalesce(sum(wr.rejected), 0)::numeric
                        / sum(wr.accepted + wr.rejected + wr.rework), 4)
             else 0 end)
    into v_totals
    from public.work_receipts wr
   where wr.receipt_date between p_from and p_to;

  select jsonb_build_object(
           'orders',    count(*),
           'finished',  coalesce(sum(finished), 0)::integer,
           'delivered', coalesce(sum(delivered), 0)::integer,
           'revenue',   public.fn_money(coalesce(sum(case when final then actual_revenue
                                                          else expected_revenue end), 0)),
           'cost',      public.fn_money(coalesce(sum(total_cost), 0)),
           'profit',    public.fn_money(coalesce(sum(case when final then actual_profit
                                                          else expected_profit end), 0)),
           'margin',    case when coalesce(sum(case when final then actual_revenue
                                                    else expected_revenue end), 0) > 0
                          then round(100 * coalesce(sum(case when final then actual_profit
                                                             else expected_profit end), 0)
                                     / sum(case when final then actual_revenue
                                                else expected_revenue end), 1)
                        end)
    into v_orders
    from public.fn_order_costs(p_from, p_to);

  select coalesce(jsonb_agg(x order by x ->> 'share' desc), '[]'::jsonb) into v_stages
  from (
    select jsonb_build_object(
             'stage_code', st.stage_code,
             'stage', st.name_ar,
             'rejected', coalesce(sum(wr.rejected), 0)::integer,
             'share', case when coalesce(sum(wr.accepted + wr.rejected + wr.rework), 0) > 0
                          then round(coalesce(sum(wr.rejected), 0)::numeric
                                     / sum(wr.accepted + wr.rejected + wr.rework), 4)
                          else 0 end) as x
    from public.production_order_stages st
    left join public.work_assignments wa
           on wa.stage_code = st.stage_code
          and wa.bundle_id in (select id from public.bundles where order_id = st.order_id)
    left join public.work_receipts wr
           on wr.assignment_id = wa.id and wr.receipt_date between p_from and p_to
    group by st.stage_code, st.name_ar
    having coalesce(sum(wr.rejected), 0) > 0
  ) s;

  select coalesce(jsonb_agg(x order by x ->> 'accepted' desc), '[]'::jsonb) into v_workers
  from (
    select jsonb_build_object(
             'employee_id', e.id, 'code', e.code, 'name', e.full_name,
             'accepted', coalesce(sum(wr.accepted), 0)::integer,
             'amount', public.fn_money(coalesce(sum(wr.amount), 0))) as x
    from public.employees e
    left join public.work_assignments wa on wa.employee_id = e.id
    left join public.work_receipts wr
           on wr.assignment_id = wa.id and wr.receipt_date between p_from and p_to
    group by e.id, e.code, e.full_name
    having coalesce(sum(wr.accepted), 0) > 0
  ) w;

  v_out := jsonb_build_object(
    'totals', v_totals,
    'finished', (v_orders ->> 'finished')::integer,
    'delivered', (v_orders ->> 'delivered')::integer,
    'orders_totals', v_orders,
    'stages', v_stages,
    'workers', v_workers,
    'money', v_money);

  return v_out;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_alerts() — what the dashboard shows in the warning strip.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_alerts()
returns jsonb
language sql
stable
security definer
set search_path = public, pg_temp
as $$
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
    select o.code, o.due_date, (current_date - o.due_date) as days_late, o.id as order_id
    from public.production_orders o
    where o.status = 'open' and o.due_date is not null and o.due_date < current_date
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
                and s2.seq = (select max(seq) from public.production_order_stages
                               where order_id = o.id)), 0)::integer as remaining,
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
    from public.bundles b join public.production_orders o on o.id = b.order_id
    where b.status = 'held'
  )
  select jsonb_build_object(
    'today', current_date,
    'late_orders',   coalesce((select jsonb_agg(to_jsonb(x) order by x.days_late desc) from late_orders x), '[]'::jsonb),
    'late_stages',   coalesce((select jsonb_agg(to_jsonb(x) order by x.days_late desc) from late_stages x), '[]'::jsonb),
    'stages_due_soon', '[]'::jsonb,
    'estimates',     coalesce((select jsonb_agg(to_jsonb(x) order by x.code) from estimates x), '[]'::jsonb),
    'low_supplies',  coalesce((select jsonb_agg(to_jsonb(x) order by x.name) from low_supplies x), '[]'::jsonb),
    'held_bundles',  coalesce((select jsonb_agg(to_jsonb(x)) from held x), '[]'::jsonb));
$$;
