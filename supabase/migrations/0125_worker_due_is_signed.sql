-- A worker's balance was clamped at zero, so an overpayment vanished: the
-- screens rebuild the wage as "balance + paid", which then reported the payment
-- itself as earnings (Sameh: paid 1,142.86, receipts worth 0.00, wage 1,142.86).
--
-- The balance is now the honest difference (earned - paid) and may be negative,
-- which reads as "paid more than he earned". Both the screens and the two views
-- (v_ui_workers, v_worker_due) derive the wage from this number, so they report
-- the real earnings again.
-- ---------------------------------------------------------------------------

create or replace function public.fn_worker_due(p_employee uuid)
returns numeric
language plpgsql
stable security definer
set search_path to 'public', 'pg_temp'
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
    v_earned := v_earned + public.fn_fixed_pay_accrued(p_employee, v_start, public.fn_today());
  end if;

  /* السالب يعني إن اللي اتصرف أكتر من المستحق، ولازم يبان مش يتصفّر. */
  return public.fn_money(coalesce(v_earned, 0) - coalesce(v_paid, 0));
end;
$$;

grant execute on function public.fn_worker_due(uuid) to authenticated;
