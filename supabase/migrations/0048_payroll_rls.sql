-- =============================================================================
-- 0048 — expose the payroll tables to the app, under the same rules as the rest
--
-- A new table is invisible to the frontend until it has a grant and a policy.
-- Without this the wage panel would read nothing and look broken — the exact
-- failure mode 0045 was written to cure. The pattern is copied from 0015 on
-- purpose: reads gated by the permission that guards the module, writes only
-- through SECURITY DEFINER RPCs.
-- =============================================================================

do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('employee_pay_terms',           'worker.payroll.view'),
      ('worker_payment_allocations',   'worker.payroll.view'),
      ('employee_attendance',          'worker.payroll.view')
    ) as t(tbl, perm)
  loop
    execute format('alter table public.%I enable row level security', r.tbl);
    execute format('grant select on public.%I to authenticated', r.tbl);
    execute format('drop policy if exists %I on public.%I', 'read_' || r.tbl, r.tbl);
    execute format(
      'create policy %I on public.%I for select to authenticated using (public.has_permission(%L))',
      'read_' || r.tbl, r.tbl, r.perm);
  end loop;
end $$;

-- The worker's own screens read their terms and receipts. RLS above gates on
-- worker.payroll.view, which a worker does not hold, so grant the one extra
-- path they need: their own pay term, and nothing about a colleague's.
drop policy if exists read_own_pay_terms on public.employee_pay_terms;
create policy read_own_pay_terms on public.employee_pay_terms
  for select to authenticated
  using (exists (
    select 1 from public.profiles p
     where p.id = auth.uid() and p.employee_id = employee_pay_terms.employee_id));

-- A per-worker view of what they are owed, so شغلي can show it without the
-- browser summing receipts it is not allowed to read.
create or replace view public.v_worker_due as
  select
    e.id           as employee_id,
    e.code,
    e.full_name,
    public.fn_money(coalesce(r.earned, 0))                          as earned_total,
    public.fn_money(coalesce(p.paid, 0))                            as paid_total,
    public.fn_money(coalesce(r.earned, 0) - coalesce(p.paid, 0))    as due_total
  from public.employees e
  left join lateral (
    select sum(wr.amount) as earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = e.id
  ) r on true
  left join lateral (
    select sum(wp.amount) as paid
      from public.worker_payments wp
     where wp.employee_id = e.id
  ) p on true;

alter view public.v_worker_due set (security_invoker = true);
grant select on public.v_worker_due to authenticated;

-- Realtime on the new floor signal that a receipt was posted: the worker's
-- screen learns their earnings moved without polling.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.work_receipts;
    exception when duplicate_object then null;
    end;
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- The worker's own figures
--
-- v_worker_due is security_invoker, so it is only as visible as the tables under
-- it — which a worker cannot read. That is right for the office screens and
-- useless for شغلي. This function answers the same question for the caller only,
-- as the definer, and refuses anyone without an employee card. It returns no
-- colleague's numbers because there is nothing to filter: the employee id is
-- taken from the caller's own profile.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_my_pay()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_emp uuid;
  v_row record;
begin
  select p.employee_id into v_emp
    from public.profiles p
   where p.id = auth.uid() and p.is_active;

  if v_emp is null then
    perform public.fn_raise('E_NO_EMPLOYEE', 'this login is not linked to an employee card');
  end if;

  select * into v_row from public.v_worker_due where employee_id = v_emp;

  return jsonb_build_object(
    'employee_id', v_emp,
    'code',        v_row.code,
    'earned_total', v_row.earned_total,
    'paid_total',   v_row.paid_total,
    'due_total',    v_row.due_total,
    'pay_basis',   (public.fn_pay_term(v_emp, current_date, null)).pay_basis);
end;
$$;

revoke all on function public.rpc_my_pay() from public, anon;
grant execute on function public.rpc_my_pay() to authenticated;
