-- =============================================================================
-- 0046 — the payroll run pays each worker by their own basis
--
-- The old run assumed everybody was paid by the bundle: it summed receipts in
-- the month and paid that. A monthly foreman has no receipts, so the run paid
-- them nothing; and because the only guard was "a payment with the same
-- period_from/period_to exists", a hand-made payment with a different period
-- left the run free to pay the same earnings a second time.
--
-- This version computes what each worker is owed from the basis on their pay
-- term, and settles receipts through allocations so "already paid" lives in the
-- data. A second run in the same month finds nothing left to settle and pays
-- nothing — not because a period matched, but because the receipts are marked.
--
-- Daily pay needs attendance, which the schema did not have. Rather than guess
-- a daily worker's days from receipt dates, attendance is recorded. One row per
-- worker per day; `days` defaults to 1 so half days are expressible.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Attendance, for daily-paid workers
-- -----------------------------------------------------------------------------
create table if not exists public.employee_attendance (
  id          uuid primary key default gen_random_uuid(),
  employee_id uuid not null references public.employees (id) on delete cascade,
  work_date   date not null,
  days        numeric(4,2) not null default 1 check (days > 0 and days <= 1),
  notes       text,
  created_by  uuid,
  created_at  timestamptz not null default now(),
  unique (employee_id, work_date)
);

create index if not exists employee_attendance_date_idx
  on public.employee_attendance (employee_id, work_date);

create or replace function public.rpc_mark_attendance(
  p_employee uuid,
  p_date     date,
  p_days     numeric default 1,
  p_notes    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.employee_attendance;
begin
  perform public.fn_require('worker.payroll.manage');

  if coalesce(p_days, 0) <= 0 or coalesce(p_days, 0) > 1 then
    perform public.fn_raise('E_INVALID', 'days must be between 0 and 1');
  end if;
  if p_date > current_date then
    perform public.fn_raise('E_INVALID', 'cannot record attendance in the future');
  end if;

  insert into public.employee_attendance
    (employee_id, work_date, days, notes, created_by)
  values
    (p_employee, p_date, p_days, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  on conflict (employee_id, work_date) do update
    set days = excluded.days, notes = excluded.notes
  returning * into v_row;

  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. What one worker is owed for a period, by basis
--
-- Returned as a row so the run can show the working: the basis, the amount, and
-- for piece work how much of it is still unsettled.
-- -----------------------------------------------------------------------------
create or replace function public.fn_period_due(
  p_employee uuid,
  p_from     date,
  p_to       date
)
returns table (
  pay_basis   text,
  earned      numeric,
  already_paid numeric,
  due         numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term    public.employee_pay_terms;
  v_earned  numeric := 0;
  v_paid    numeric := 0;
  v_months  numeric;
  v_weeks   numeric;
  v_days    numeric;
  v_basis   text;
begin
  v_term := public.fn_pay_term(p_employee, p_to, null);
  v_basis := coalesce(v_term.pay_basis, 'piece');

  if v_basis = 'piece' then
    /* Earnings are the receipts dated in the period. Already-paid is the money
       allocated against those same receipts, so a receipt settled by an earlier
       run (or by a hand-made payment) is not paid again. */
    select coalesce(sum(wr.amount), 0),
           coalesce(sum(public.fn_receipt_paid(wr.id)), 0)
      into v_earned, v_paid
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = p_employee
       and wr.receipt_date between p_from and p_to;

  elsif v_basis = 'monthly' then
    v_months := (extract(year from p_to) - extract(year from p_from)) * 12
                + (extract(month from p_to) - extract(month from p_from)) + 1;
    v_earned := v_term.monthly_salary * v_months;
    /* A salaried worker's payment for the same period is the guard against a
       double run: their pay is not tied to receipts, so period identity is what
       identifies it. */
    select coalesce(sum(wp.amount), 0) into v_paid
      from public.worker_payments wp
     where wp.employee_id = p_employee
       and wp.period_from = p_from
       and wp.period_to = p_to;

  elsif v_basis = 'weekly' then
    v_weeks := greatest(1, round(((p_to - p_from) + 1) / 7.0));
    v_earned := v_term.weekly_salary * v_weeks;
    select coalesce(sum(wp.amount), 0) into v_paid
      from public.worker_payments wp
     where wp.employee_id = p_employee
       and wp.period_from = p_from
       and wp.period_to = p_to;

  elsif v_basis = 'daily' then
    select coalesce(sum(a.days), 0) into v_days
      from public.employee_attendance a
     where a.employee_id = p_employee
       and a.work_date between p_from and p_to;
    v_earned := v_term.daily_wage * v_days;
    select coalesce(sum(wp.amount), 0) into v_paid
      from public.worker_payments wp
     where wp.employee_id = p_employee
       and wp.period_from = p_from
       and wp.period_to = p_to;
  end if;

  pay_basis    := v_basis;
  earned       := public.fn_money(coalesce(v_earned, 0));
  already_paid := public.fn_money(coalesce(v_paid, 0));
  due          := public.fn_money(greatest(0, coalesce(v_earned, 0) - coalesce(v_paid, 0)));
  return next;
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. The monthly run
-- -----------------------------------------------------------------------------
create or replace function public.rpc_post_monthly_salaries(
  p_month   date,
  p_account uuid default null,
  p_key     text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_from    date := date_trunc('month', p_month)::date;
  v_to      date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_account uuid := p_account;
  v_emp     record;
  v_due     record;
  v_pay     jsonb;
  v_lines   jsonb;
  v_rec     record;
  v_count   integer := 0;
  v_total   numeric := 0;
  v_skipped integer := 0;
begin
  perform public.fn_require('worker.payment.create');

  if p_month is null then
    perform public.fn_raise('E_REQUIRED', 'pick a month');
  end if;
  if v_to > current_date then
    perform public.fn_raise('E_INVALID', 'this month has not finished yet');
  end if;

  if v_account is null then
    select id into v_account from public.financial_accounts
     where is_active and account_type = 'cash' order by created_at limit 1;
  end if;
  if v_account is null then
    perform public.fn_raise('E_NOT_FOUND', 'there is no cash account to pay from');
  end if;

  for v_emp in select id, full_name from public.employees where status = 'active'
  loop
    select * into v_due from public.fn_period_due(v_emp.id, v_from, v_to);

    if v_due.due <= 0 then
      v_skipped := v_skipped + 1;
      continue;
    end if;

    /* For piece work the run settles the receipts themselves, so the money and
       the earnings row agree to the piaster. For a salaried worker there are no
       receipts to settle; the payment stands on its own and the period is what
       identifies it. */
    if v_due.pay_basis = 'piece' then
      select coalesce(jsonb_agg(jsonb_build_object(
               'receipt_id', wr.id,
               'amount', wr.amount - public.fn_receipt_paid(wr.id))), '[]'::jsonb)
        into v_lines
        from public.work_receipts wr
        join public.work_assignments wa on wa.id = wr.assignment_id
       where wa.employee_id = v_emp.id
         and wr.receipt_date between v_from and v_to
         and wr.amount - public.fn_receipt_paid(wr.id) > 0;
    else
      v_lines := '[]'::jsonb;
    end if;

    v_pay := public.rpc_pay_worker(
      v_emp.id, v_due.due, v_account, v_to, v_lines,
      'راتب ' || to_char(v_from, 'YYYY-MM'), null);

    /* The run needs its period on the payment so a second run of the same month
       is recognised for salaried workers. rpc_pay_worker does not take a period
       because a hand-made payment is not necessarily for one. */
    update public.worker_payments
       set period_from = v_from, period_to = v_to
     where id = (v_pay ->> 'id')::uuid;

    v_count := v_count + 1;
    v_total := v_total + v_due.due;
  end loop;

  perform public.fn_audit('post_salaries', 'worker_payments', to_char(v_from, 'YYYY-MM'), null,
                          jsonb_build_object('employees', v_count, 'total', v_total,
                                             'skipped', v_skipped));
  return jsonb_build_object('month', to_char(v_from, 'YYYY-MM'),
                            'employees', v_count,
                            'skipped', v_skipped,
                            'total', public.fn_money(v_total));
end;
$$;
