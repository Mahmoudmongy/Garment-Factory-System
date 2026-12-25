-- ============================================================================
-- 0114 — توزيع الأجور الثابتة على أوامر الإنتاج + احتساب تغيير الراتب بالنسب.
--
-- قرارات المالك (2026-12-25):
--  1) الأجور الثابتة (شهري/أسبوعي/يومي) تُحمّل على أوامر الإنتاج بنسبة عدد
--     القطع المنجزة: أمر 100 من إجمالي 1100 يأخذ 100/1100 من أجر الفترة.
--  2) تغيير الراتب وسط الشهر يُحتسب بالنسب: أيام ما قبل التغيير بالسعر القديم
--     وأيام ما بعده بالجديد.
--
-- التنفيذ:
--  * fn_fixed_pay_accrued: استحقاق الأجر الثابت لفترة بتحليل شرائح شروط الأجر،
--    ويقسّم الشهر على أيامه عند تغيير الراتب، ويستخدم الحضور لأجر اليومي.
--  * fn_worker_due و fn_period_due: يستخدمان نفس الاستحقاق النسبي، فيتطابق
--    التشغيل والبوابة والتكلفة على مصدر واحد.
--  * fn_order_costs: يضيف لكل أمر حصته من أجر الشهر الثابت = إجمالي الأجر
--    الثابت × قطع الأمر / قطع المصنع في الشهر. يُضاف إلى wages وtotal_cost
--    وربحية الأمر وتكلفة القطعة.
--
-- الأجر الثابت يُحتسب على أساس الاستحقاق (شرط الأجر والحضور) لا على أساس
-- تاريخ الصرف، حتى لا يؤثر تأخير الصرف على تكلفة الشهر.
-- ============================================================================
begin;

create or replace function public.fn_fixed_pay_accrued(
  p_employee uuid,
  p_from     date,
  p_to       date
)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term    record;
  v_start   date;
  v_end     date;
  v_total   numeric := 0;
  v_m       date;
  v_m_end   date;
  v_os      date;
  v_oe      date;
  v_days    numeric;
begin
  if p_from is null or p_to is null or p_to < p_from then
    return 0;
  end if;

  for v_term in
    select t.pay_basis, t.monthly_salary, t.weekly_salary, t.daily_wage,
           t.effective_from,
           lead(t.effective_from) over (order by t.effective_from) as next_from
      from public.employee_pay_terms t
     where t.employee_id = p_employee
       and t.stage_key is null
       and t.effective_from <= p_to
     order by t.effective_from
  loop
    v_start := greatest(v_term.effective_from, p_from);
    v_end   := least(coalesce(v_term.next_from, p_to + 1), p_to + 1);
    if v_end <= v_start then
      continue;
    end if;

    if v_term.pay_basis = 'monthly' and coalesce(v_term.monthly_salary, 0) > 0 then
      /* الشهر يُقسَّم على أيامه، فالتغيير في منتصفه يُحتسب بالنسب. */
      v_m := date_trunc('month', v_start)::date;
      while v_m < v_end loop
        v_m_end := (v_m + interval '1 month')::date;
        v_os := greatest(v_start, v_m);
        v_oe := least(v_end, v_m_end);
        if v_oe > v_os then
          v_total := v_total + coalesce(v_term.monthly_salary, 0)
                     * (v_oe - v_os)::numeric
                     / extract(day from (v_m_end - interval '1 day'))::numeric;
        end if;
        v_m := v_m_end;
      end loop;

    elsif v_term.pay_basis = 'weekly' and coalesce(v_term.weekly_salary, 0) > 0 then
      v_total := v_total + coalesce(v_term.weekly_salary, 0)
                 * (v_end - v_start)::numeric / 7.0;

    elsif v_term.pay_basis = 'daily' and coalesce(v_term.daily_wage, 0) > 0 then
      select coalesce(sum(a.days), 0) into v_days
        from public.employee_attendance a
       where a.employee_id = p_employee
         and a.work_date >= v_start
         and a.work_date < v_end;
      v_total := v_total + coalesce(v_term.daily_wage, 0) * v_days;
    end if;
  end loop;

  return public.fn_money(v_total);
end;
$$;

revoke all on function public.fn_fixed_pay_accrued(uuid, date, date) from public, anon, authenticated;
grant execute on function public.fn_fixed_pay_accrued(uuid, date, date) to service_role;

create or replace function public.fn_worker_due(p_employee uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_paid   numeric := 0;
  v_earned numeric := 0;
  v_start  date;
begin
  select coalesce(sum(wp.amount), 0) into v_paid
    from public.worker_payments wp
   where wp.employee_id = p_employee
     and wp.status = 'active';

  /* أجر القطعة من الإيصالات (صفر للثابت)، + استحقاق الأجر الثابت النسبي. */
  select coalesce(sum(wr.amount), 0) into v_earned
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = p_employee;

  select min(t.effective_from) into v_start
    from public.employee_pay_terms t
   where t.employee_id = p_employee
     and t.stage_key is null;

  if v_start is not null then
    v_earned := v_earned + public.fn_fixed_pay_accrued(p_employee, v_start, current_date);
  end if;

  return public.fn_money(greatest(0, coalesce(v_earned, 0) - coalesce(v_paid, 0)));
end;
$$;

create or replace function public.fn_period_due(
  p_employee uuid,
  p_from     date,
  p_to       date
)
returns table (
  pay_basis    text,
  earned       numeric,
  already_paid numeric,
  due          numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term    public.employee_pay_terms;
  v_basis   text;
  v_piece   numeric := 0;
  v_alloc   numeric := 0;
  v_prepaid numeric := 0;
begin
  v_term  := public.fn_pay_term(p_employee, p_to, null);
  v_basis := coalesce(v_term.pay_basis, 'piece');

  select coalesce(sum(wr.amount), 0),
         coalesce(sum(public.fn_receipt_paid(wr.id)), 0)
    into v_piece, v_alloc
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = p_employee
     and wr.receipt_date between p_from and p_to;

  v_piece := v_piece + public.fn_fixed_pay_accrued(p_employee, p_from, p_to);

  /* المدفوع على الفترة: تخصيصات إيصالات الفترة (قطعة) + دفعات الفترة الثابتة
     التي لا تخصيص لها. الدفعات اليدوية بلا فترة يغطيها سقف fn_worker_due
     داخل تشغيل الرواتب. */
  select coalesce(sum(wp.amount), 0) into v_prepaid
    from public.worker_payments wp
   where wp.employee_id = p_employee
     and wp.status = 'active'
     and wp.period_from = p_from
     and wp.period_to = p_to
     and not exists (
       select 1 from public.worker_payment_allocations a where a.payment_id = wp.id
     );

  pay_basis    := v_basis;
  earned       := public.fn_money(coalesce(v_piece, 0));
  already_paid := public.fn_money(coalesce(v_alloc, 0) + coalesce(v_prepaid, 0));
  due          := public.fn_money(greatest(0, coalesce(v_piece, 0)
                                            - coalesce(v_alloc, 0) - coalesce(v_prepaid, 0)));
  return next;
end;
$$;

/* v_ui_workers عليها security_invoker وبتنادي fn_worker_due كـauthenticated،
   فلازم تفضل متاحة للدور ده (زي 0079). الحجب بيتم على مستوى الصلاحيات. */
revoke all on function public.fn_worker_due(uuid) from public, anon;
grant execute on function public.fn_worker_due(uuid) to authenticated, service_role;

revoke all on function public.fn_period_due(uuid, date, date) from public, anon, authenticated;
grant execute on function public.fn_period_due(uuid, date, date) to service_role;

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
  delivery_revenue as (
    select d.order_id,
           coalesce(sum(d.quantity * d.unit_price), 0) as gross,
           coalesce(sum(coalesce(ret.returned_qty, 0) * d.unit_price), 0) as returned_value
      from public.deliveries d
      left join (
        select cr.delivery_id, sum(rl.quantity)::integer as returned_qty
          from public.customer_returns cr
          join public.customer_return_lines rl on rl.return_id = cr.id
         where cr.status = 'active'
         group by cr.delivery_id
      ) ret on ret.delivery_id = d.id
     group by d.order_id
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
  fixed_pool_by_month as (
    -- إجمالي الأجر الثابت المستحق في الشهر: شهري/أسبوعي/يومي فقط.
    select m.month,
           coalesce(sum(public.fn_fixed_pay_accrued(
             e.id, m.month, (m.month + interval '1 month - 1 day')::date)), 0) as total
      from (select distinct month from finished_by_month) m
     cross join public.employees e
     group by m.month
  ),
  fixed_wage_share as (
    -- توزيع أجر الشهر الثابت على أوامر الشهر بنسبة القطع المنجزة.
    select fm.order_id,
           coalesce(sum(fp.total * fm.finished / nullif(ff.total_finished, 0)), 0) as total
      from finished_by_month fm
      join factory_finished_by_month ff on ff.month = fm.month
      join fixed_pool_by_month fp on fp.month = fm.month
     group by fm.order_id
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
  wages_all as (
    select b.id as order_id,
           coalesce(w.total, 0) + coalesce(fw.total, 0) as total
      from base b
      left join wages w on w.order_id = b.id
      left join fixed_wage_share fw on fw.order_id = b.id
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
  inv_parts as (
    -- Legacy invoices with no delivery mapping retain their old order link.
    select i.order_id, sum(i.subtotal) as total
      from public.invoices i
     where i.status = 'active' and i.order_id is not null
       and not exists (select 1 from public.invoice_delivery_lines idl where idl.invoice_id = i.id)
     group by i.order_id
    union all
    -- New invoices are attributed from the exact delivery lines they document.
    select d.order_id, sum(idl.quantity * idl.unit_price) as total
      from public.invoice_delivery_lines idl
      join public.invoices i on i.id = idl.invoice_id and i.status = 'active'
      join public.delivery_lines dl on dl.id = idl.delivery_line_id
      join public.deliveries d on d.id = dl.delivery_id
     group by d.order_id
  ),
  inv as (
    select parts.order_id, sum(parts.total) as total
      from inv_parts parts
     group by parts.order_id
  )
  select b.id, b.code, b.customer_name, b.status,
         b.status = 'completed' as final,
         b.quantity as ordered,
         f.finished,
         f.delivered,
         f.returned,
         b.unit_price,
         public.fn_money(coalesce(m.total, 0)) as materials,
         public.fn_money(coalesce(wa.total, 0)) as wages,
         public.fn_money(coalesce(s.total, 0)) as shipping,
         public.fn_money(coalesce(d.total, 0)) as direct_expenses,
         public.fn_money(coalesce(ov.total, 0)) as overhead,
         public.fn_money(coalesce(m.total,0) + coalesce(wa.total, 0) + coalesce(s.total,0)
           + coalesce(d.total,0) + coalesce(ov.total,0)) as total_cost,
         public.fn_money(b.quantity * b.unit_price) as expected_revenue,
         public.fn_money(greatest(coalesce(dr.gross,0) - coalesce(dr.returned_value,0), 0)) as actual_revenue,
         public.fn_money(b.quantity * b.unit_price - (coalesce(m.total,0) + coalesce(wa.total, 0)
           + coalesce(s.total,0) + coalesce(d.total,0) + coalesce(ov.total,0))) as expected_profit,
         public.fn_money(greatest(coalesce(dr.gross,0) - coalesce(dr.returned_value,0), 0)
           - (coalesce(m.total,0) + coalesce(wa.total, 0) + coalesce(s.total,0)
              + coalesce(d.total,0) + coalesce(ov.total,0))) as actual_profit,
         case when f.finished > 0 then round((coalesce(m.total,0) + coalesce(wa.total, 0)
           + coalesce(s.total,0) + coalesce(d.total,0) + coalesce(ov.total,0)) / f.finished, 2) end as cost_per_piece,
         public.fn_money(coalesce(v.total, 0)) as invoiced
    from base b
    join fin f on f.id = b.id
    left join delivery_revenue dr on dr.order_id = b.id
    left join wages_all wa on wa.order_id = b.id
    left join mats m on m.order_id = b.id
    left join direct d on d.order_id = b.id
    left join ship s on s.order_id = b.id
    left join overhead ov on ov.order_id = b.id
    left join inv v on v.order_id = b.id
   order by b.code;
end;
$function$;

revoke all on function public.fn_order_costs(date, date) from public, anon;
grant execute on function public.fn_order_costs(date, date) to authenticated, service_role;

commit;
