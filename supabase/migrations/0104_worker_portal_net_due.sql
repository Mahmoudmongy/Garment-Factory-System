-- ============================================================================
-- 0104 — Worker portal shows the net accepted wage after active payouts.
--
-- The employee portal must not continue showing gross accepted wages after a
-- payout. This RPC exposes only the signed-in employee's own earned, paid and
-- remaining totals; the full ledger remains available to authorized managers.
-- ============================================================================
begin;

create or replace function public.rpc_my_pay_summary()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_emp uuid;
  v_earned numeric := 0;
  v_paid numeric := 0;
begin
  select p.employee_id
    into v_emp
    from public.profiles p
   where p.id = auth.uid()
     and p.is_active;

  if v_emp is null then
    perform public.fn_raise('E_NO_EMPLOYEE_LINKED',
      'your login is not linked to an employee card');
  end if;

  select coalesce(sum(wr.amount), 0)
    into v_earned
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = v_emp;

  select coalesce(sum(wp.amount), 0)
    into v_paid
    from public.worker_payments wp
   where wp.employee_id = v_emp
     and wp.status = 'active';

  return jsonb_build_object(
    'earned_accepted', public.fn_money(v_earned),
    'paid_total', public.fn_money(v_paid),
    'remaining_due', public.fn_money(greatest(v_earned - v_paid, 0))
  );
end;
$$;

revoke all on function public.rpc_my_pay_summary() from public, anon;
grant execute on function public.rpc_my_pay_summary() to authenticated, service_role;

commit;
