-- ============================================================================
-- 0023 — view security repair
--
-- `create or replace view` drops the reloptions, so every view redefined after
-- 0014 silently lost security_invoker and started running as the view owner.
-- The owner is postgres, which bypasses RLS: a foreman could read
-- v_account_balances, v_workers (payroll) and v_customer_accounts in full even
-- though the policies in 0014 deny it. Re-apply the flag to every view and keep
-- it applied for views defined from here on.
-- ============================================================================

do $$
declare v record;
begin
  for v in
    select c.relname from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind = 'v'
  loop
    execute format('alter view public.%I set (security_invoker = true)', v.relname);
  end loop;
end $$;

-- A view over invoices/payments must not become a way around the policies on the
-- tables underneath. These are the money views; the two that carry payroll
-- (v_workers, v_customer_accounts) get an explicit guard on top of the flag.
-- Payroll is a different permission from the staff directory: a foreman may need
-- the name and phone of a worker without seeing what they earn. Money columns are
-- masked rather than the row hidden, so pickers still work.
create or replace view public.v_workers with (security_invoker = true) as
select e.id, e.code, e.name, e.kind, e.job_title, e.phone, e.is_active,
       case when pay then coalesce(w.earned, 0::numeric) end as earned_total,
       case when pay then coalesce(p.paid, 0::numeric) end as paid_total,
       case when pay then coalesce(w.earned, 0::numeric) - coalesce(p.paid, 0::numeric) end as remaining_due,
       coalesce(w.accepted, 0::numeric) as accepted_total,
       coalesce(w.rejected, 0::numeric) as rejected_total,
       pr.id is not null as has_login, pr.username as login_username,
       pay as can_see_pay
  from public.employees e
  left join public.profiles pr on pr.employee_id = e.id
  cross join lateral (
    select public.has_permission('worker.financial.view')
        or e.id = (select employee_id from public.profiles where id = auth.uid()) as pay) vis
  left join lateral (
    select sum(wa.wage_amount::numeric) as earned,
           sum(wa.accepted_qty) as accepted,
           sum(wa.rejected_qty) as rejected
      from public.work_assignments wa
     where wa.employee_id = e.id and wa.received_at is not null) w on true
  left join lateral (
    select -sum(t.amount) as paid
      from public.financial_transactions t
     where t.employee_id = e.id and t.category = 'worker_payment'
       and t.reverses_id is null
       and not exists (select 1 from public.financial_transactions r where r.reverses_id = t.id)) p on true
 where public.has_permission('employee.view')
    or public.has_permission('worker.financial.view')
    or e.id = (select employee_id from public.profiles where id = auth.uid());

create or replace view public.v_customer_accounts with (security_invoker = true) as
select c.id as customer_id, c.code, c.name,
       coalesce(inv.total, 0::numeric) as invoiced_total,
       coalesce(pay.total, 0::numeric) as paid_total,
       coalesce(pay.total, 0::numeric) - coalesce(alloc.total, 0::numeric) as unallocated_total,
       coalesce(inv.total, 0::numeric) - coalesce(alloc.total, 0::numeric)
         - coalesce(cn.total, 0::numeric) as outstanding_total
  from public.customers c
  left join lateral (
    select sum(i.amount) as total from public.invoices i
     where i.customer_id = c.id and i.status = 'open') inv on true
  left join lateral (
    select sum(p2.amount) as total from public.payments p2
     where p2.customer_id = c.id and p2.status = 'open') pay on true
  left join lateral (
    select sum(pa.amount) as total
      from public.payment_allocations pa
      join public.payments p3 on p3.id = pa.payment_id and p3.status = 'open'
      join public.invoices i2 on i2.id = pa.invoice_id and i2.status = 'open'
     where p3.customer_id = c.id) alloc on true
  left join lateral (
    select sum(cn2.amount) as total from public.credit_notes cn2
     where cn2.customer_id = c.id and cn2.status = 'open') cn on true
 where public.has_permission('customer.financial.view')
    or public.has_permission('customer.view');

-- Guard against the next regression: fail loudly if any view is left without the
-- flag, instead of leaking silently.
do $$
declare n integer;
begin
  select count(*) into n
    from pg_class c join pg_namespace ns on ns.oid = c.relnamespace
   where ns.nspname = 'public' and c.relkind = 'v'
     and not coalesce(c.reloptions::text like '%security_invoker=true%', false);
  if n > 0 then
    raise exception 'E_VIEW_SECURITY — % view(s) without security_invoker', n;
  end if;
end $$;
