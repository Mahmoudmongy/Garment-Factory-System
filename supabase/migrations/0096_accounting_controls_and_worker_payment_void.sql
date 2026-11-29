-- ============================================================================
-- 0096 — حماية دفاتر الموردين والموظفين والعكس المالي.
-- This migration is stacked on PR #46 (0095); do not apply independently.
-- ============================================================================
begin;

-- 1. Preserve the exact status of worker payouts and make voiding reversible.
alter table public.worker_payments
  add column if not exists status text not null default 'active'
    check (status in ('active','void')),
  add column if not exists void_reason text,
  add column if not exists voided_at timestamptz,
  add column if not exists voided_by uuid references public.profiles(id);

create index if not exists worker_payments_active_employee_idx
  on public.worker_payments(employee_id, payment_date)
  where status = 'active';

comment on column public.worker_payments.status is
  'Active payouts affect worker due and receipt allocations; void payouts remain as an audit record.';

-- 2. Only active worker payments settle receipts or reduce the worker balance.
create or replace function public.fn_receipt_paid(p_receipt uuid)
returns numeric
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(sum(a.amount), 0)
    from public.worker_payment_allocations a
    join public.worker_payments wp on wp.id = a.payment_id
   where a.receipt_id = p_receipt
     and wp.status = 'active';
$$;

create or replace function public.fn_worker_due(p_employee uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term    public.employee_pay_terms;
  v_basis   text;
  v_earned  numeric := 0;
  v_paid    numeric := 0;
  v_start   date;
  v_months  numeric;
  v_days    numeric;
begin
  /* المستحق من بداية التعاقد لحد النهارده. المدفوع هو إجمالي
     worker_payments زي ما v_ui_workers بيحسبه بالظبط — لو حسبناه
     بالتوزيعات بس، دفعة بدون توزيع (سلفة) مش هتقلل المستحق هنا بينما
     الشاشة بتعرضه مقلول، والزرار يتفتح على مبلغ والـRPC يرفضه. */
  v_term  := public.fn_pay_term(p_employee, current_date, null);
  v_basis := coalesce(v_term.pay_basis, 'piece');
  v_start := coalesce(v_term.effective_from, current_date);

  select coalesce(sum(wp.amount), 0) into v_paid
    from public.worker_payments wp
   where wp.employee_id = p_employee and wp.status = 'active';

  if v_basis = 'piece' then
    select coalesce(sum(wr.amount), 0) into v_earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = p_employee;

  elsif v_basis = 'monthly' then
    v_months := (extract(year from current_date) - extract(year from v_start)) * 12
                + (extract(month from current_date) - extract(month from v_start)) + 1;
    v_earned := coalesce(v_term.monthly_salary, 0) * greatest(0, v_months);

  elsif v_basis = 'weekly' then
    v_earned := coalesce(v_term.weekly_salary, 0)
                * greatest(0, round((current_date - v_start + 1) / 7.0));

  elsif v_basis = 'daily' then
    select coalesce(sum(a.days), 0) into v_days
      from public.employee_attendance a
     where a.employee_id = p_employee
       and a.work_date <= current_date;
    v_earned := coalesce(v_term.daily_wage, 0) * v_days;

  else
    select coalesce(sum(wr.amount), 0) into v_earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = p_employee;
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
       and wp.status = 'active'
       and wp.period_from = p_from
       and wp.period_to = p_to;

  elsif v_basis = 'weekly' then
    v_weeks := greatest(1, round(((p_to - p_from) + 1) / 7.0));
    v_earned := v_term.weekly_salary * v_weeks;
    select coalesce(sum(wp.amount), 0) into v_paid
      from public.worker_payments wp
     where wp.employee_id = p_employee
       and wp.status = 'active'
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
       and wp.status = 'active'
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

-- 3. Serialize pay-term changes and payouts for the same employee.
create or replace function public.rpc_set_pay_terms(
  p_employee       uuid,
  p_pay_basis      text,
  p_piece_rate     numeric default 0,
  p_monthly_salary numeric default 0,
  p_weekly_salary  numeric default 0,
  p_daily_wage     numeric default 0,
  p_stage_key      text default null,
  p_effective_from date default null,
  p_notes          text default null,
  p_key            text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.employee_pay_terms;
  v_on  date := coalesce(p_effective_from, current_date);
begin
  perform public.fn_require('worker.payroll.manage');

  perform 1 from public.employees where id = p_employee for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  if coalesce(btrim(p_pay_basis), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'pick how this worker is paid');
  end if;
  if p_pay_basis not in ('piece', 'monthly', 'weekly', 'daily') then
    perform public.fn_raise('E_INVALID', 'unknown pay basis');
  end if;

  /* The amount that matters must be filled in. A monthly worker with a zero
     salary is almost certainly a half-filled form, and it silently pays
     nothing at month end — worth refusing rather than discovering later. */
  if p_pay_basis = 'piece' and coalesce(p_piece_rate, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the piece rate');
  end if;
  if p_pay_basis = 'monthly' and coalesce(p_monthly_salary, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the monthly salary');
  end if;
  if p_pay_basis = 'weekly' and coalesce(p_weekly_salary, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the weekly wage');
  end if;
  if p_pay_basis = 'daily' and coalesce(p_daily_wage, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the daily wage');
  end if;

  if not exists (select 1 from public.employees where id = p_employee) then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  insert into public.employee_pay_terms
    (employee_id, pay_basis, stage_key, piece_rate, monthly_salary,
     weekly_salary, daily_wage, effective_from, notes, created_by)
  values
    (p_employee, p_pay_basis, nullif(btrim(coalesce(p_stage_key, '')), ''),
     public.fn_money(coalesce(p_piece_rate, 0)),
     public.fn_money(coalesce(p_monthly_salary, 0)),
     public.fn_money(coalesce(p_weekly_salary, 0)),
     public.fn_money(coalesce(p_daily_wage, 0)),
     v_on, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  on conflict (employee_id, effective_from, stage_key) do update
    set pay_basis      = excluded.pay_basis,
        piece_rate     = excluded.piece_rate,
        monthly_salary = excluded.monthly_salary,
        weekly_salary  = excluded.weekly_salary,
        daily_wage     = excluded.daily_wage,
        notes          = excluded.notes
  returning * into v_row;

  perform public.fn_audit('set_pay_terms', 'employee_pay_terms', v_row.id::text,
                          null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

create or replace function public.rpc_pay_worker(
  p_employee uuid,
  p_amount   numeric,
  p_account  uuid,
  p_date     date default null,
  p_receipts jsonb default '[]'::jsonb,
  p_notes    text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                     'employee', p_employee, 'amount', p_amount, 'account', p_account,
                     'date', coalesce(p_date, current_date), 'notes', p_notes,
                     'receipts', coalesce(p_receipts, '[]'::jsonb)));
  v_prev    jsonb;
  v_row     public.worker_payments;
  v_employee public.employees;
  v_line    jsonb;
  v_amount  numeric := public.fn_money(coalesce(p_amount, 0));
  v_alloc   numeric := 0;
  v_left    numeric;
  v_open    numeric;
  v_due     numeric;
begin
  perform public.fn_require('worker.payment.create');

  select * into v_employee from public.employees
   where id = p_employee for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'worker not found');
  end if;

  v_prev := public.fn_replay('rpc_pay_worker', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the paying account');
  end if;
  if coalesce(p_date, current_date) > current_date then
    perform public.fn_raise('E_INVALID', 'the payment date cannot be in the future');
  end if;
  if jsonb_typeof(coalesce(p_receipts, '[]'::jsonb)) <> 'array' then
    perform public.fn_raise('E_INVALID', 'receipt allocations must be an array');
  end if;
  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'the payment must be more than zero');
  end if;

  /* Never pay more than is owed. The balance comes from the pay basis, not from
     receipts alone: a salaried worker has no receipts and was therefore always
     refused. */
  v_due := public.fn_worker_due(p_employee);

  if v_amount > v_due + 0.005 then
    perform public.fn_raise('E_OVERPAY',
      'the payment is more than what this worker is owed (' || v_due || ')');
  end if;

  perform public.fn_assert_funds(p_account, -v_amount);

  insert into public.worker_payments
    (code, employee_id, account_id, amount, payment_date, notes, created_by,
     idempotency_key, request_hash)
  values
    (public.fn_next_code('PAY'), p_employee, p_account, v_amount,
     coalesce(p_date, current_date), nullif(btrim(coalesce(p_notes, '')), ''),
     auth.uid(), p_key, v_hash)
  returning * into v_row;

  for v_line in select * from jsonb_array_elements(coalesce(p_receipts, '[]'::jsonb))
  loop
    v_left := public.fn_money(coalesce((v_line ->> 'amount')::numeric, 0));
    if v_left <= 0 then
      continue;
    end if;

    /* The line cannot settle more than the receipt still owes, and the sum of
       lines cannot settle more than the payment itself. Both are asserted
       instead of clamped, so a wrong caller is told rather than silently
       trimmed. */
    perform 1
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wr.id = (v_line ->> 'receipt_id')::uuid
       and wa.employee_id = p_employee
     for update of wr;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'receipt does not belong to this worker');
    end if;

    select wr.amount - public.fn_receipt_paid(wr.id) into v_open
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wr.id = (v_line ->> 'receipt_id')::uuid
       and wa.employee_id = p_employee;

    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'receipt does not belong to this worker');
    end if;
    if v_left > v_open + 0.005 then
      perform public.fn_raise('E_INVALID', 'the line settles more than the receipt still owes');
    end if;
    if v_alloc + v_left > v_amount + 0.005 then
      perform public.fn_raise('E_INVALID', 'the lines settle more than the payment');
    end if;

    insert into public.worker_payment_allocations (payment_id, receipt_id, amount)
    values (v_row.id, (v_line ->> 'receipt_id')::uuid, v_left);

    v_alloc := v_alloc + v_left;
  end loop;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, created_by, idempotency_key)
  values
    (p_account, coalesce(p_date, current_date), 'out', v_amount,
     'دفعة لـ ' || (select full_name from public.employees where id = p_employee),
     'worker_payment', v_row.id, auth.uid(), p_key);

  perform public.fn_audit('pay_worker', 'worker_payments', v_row.id::text, null,
                          to_jsonb(v_row) || jsonb_build_object('allocated', v_alloc));
  perform public.fn_remember('rpc_pay_worker', p_key, v_hash,
                             jsonb_build_object('id', v_row.id, 'amount', v_amount,
                                                'allocated', v_alloc));
  return jsonb_build_object('id', v_row.id, 'code', v_row.code,
                            'amount', v_amount, 'allocated', v_alloc);
end;
$$;

-- 4. Worker read models must show fixed-wage accruals as well as piece earnings.
create or replace view public.v_worker_due as
  select
    e.id           as employee_id,
    e.code,
    e.full_name,
    public.fn_money(public.fn_worker_due(e.id) + coalesce(p.paid, 0)) as earned_total,
    public.fn_money(coalesce(p.paid, 0)) as paid_total,
    public.fn_money(public.fn_worker_due(e.id)) as due_total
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
     where wp.employee_id = e.id and wp.status = 'active'
  ) p on true;
alter view public.v_worker_due set (security_invoker = true);
grant select on public.v_worker_due to authenticated;

create or replace view public.v_ui_workers as
select
  e.id,
  e.code,
  e.full_name,
  e.full_name as name,
  e.job_title,
  e.department,
  e.phone,
  e.phone2,
  e.start_date,
  e.status,
  'worker'::text as kind,
  e.status = 'active'::text as is_active,
  e.craft_stages,
  case when public.fn_can_see_earnings()
       then public.fn_money(public.fn_worker_due(e.id) + coalesce(paid.paid, 0::numeric))
       else 0::numeric end as earnings_total,
  case when public.fn_can_see_earnings() then public.fn_worker_due(e.id) else 0::numeric end as remaining_due,
  case when public.fn_can_see_earnings() then public.fn_worker_due(e.id) else 0::numeric end as balance,
  coalesce(w.accepted, 0) as accepted_total,
  coalesce(w.rejected, 0) as rejected_total,
  case when public.fn_can_see_earnings()
       then public.fn_money(public.fn_worker_due(e.id) + coalesce(paid.paid, 0::numeric))
       else 0::numeric end as earned_total,
  case when public.fn_can_see_earnings() then coalesce(paid.paid, 0::numeric) else 0::numeric end as paid_total,
  e.id_document_path,
  profile.id is not null as has_login,
  profile.username as login_username
from public.employees e
  left join lateral (
    select sum(wr.amount) as earned,
           sum(wr.accepted)::integer as accepted,
           sum(wr.rejected)::integer as rejected
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = e.id
  ) w on true
  left join lateral (
    select sum(wp.amount) as paid
      from public.worker_payments wp
     where wp.employee_id = e.id and wp.status = 'active'
  ) paid on true
  left join public.profiles profile on profile.employee_id = e.id;

/* 0078 خلّى العرض security_invoker عشان صفوف employees تخضع لسياسة القارئ،
   و create or replace بيسقط الـoption. من غيره أي حد يقدر يقرا العرض يشوف
   أجور كل الصنايعية — الحجب في fn_can_see_earnings بيحمي الأعمدة، لكن
   security_invoker هو اللي بيحمي الصفوف نفسها. */
alter view public.v_ui_workers set (security_invoker = true);
grant select on public.v_ui_workers to authenticated;

-- 4a. The worker receipt screen and legacy worker balance view must also
-- exclude void payouts; a void payout must reopen the receipt/advance balance.
create or replace view public.v_ui_worker_receipts as
  with alloc as (
    select wr.id,
           wr.assignment_id,
           wr.accepted,
           wr.rejected,
           wr.rework,
           wr.amount,
           wr.receipt_date,
           public.fn_receipt_paid(wr.id) as paid_amount
      from public.work_receipts wr
  ),
  per_worker as (
    select wa.employee_id,
           sum(a.paid_amount) as allocated
      from alloc a
      join public.work_assignments wa on wa.id = a.assignment_id
     group by wa.employee_id
  ),
  paid_total as (
    select wp.employee_id, sum(wp.amount) as paid
      from public.worker_payments wp
     where wp.status = 'active'
     group by wp.employee_id
  ),
  open_calc as (
    select
      a.id,
      wa.employee_id,
      a.assignment_id,
      a.accepted,
      a.rejected,
      a.rework,
      a.amount,
      a.paid_amount,
      a.receipt_date,
      /* المبلغ المدفوع اللي لسه مامتوزّعش على إيصالات (سلفة). */
      greatest(0, coalesce(pt.paid, 0) - coalesce(pw.allocated, 0)) as unallocated,
      /* مجموع مبالغ الإيصالات اللي قبله في الترتيب الزمني — السلفة بتاكل منه. */
      coalesce(sum(a.amount) over (
        partition by wa.employee_id
        order by a.receipt_date, a.id
        rows between unbounded preceding and 1 preceding
      ), 0) as amount_before
    from alloc a
    join public.work_assignments wa on wa.id = a.assignment_id
    left join per_worker pw on pw.employee_id = wa.employee_id
    left join paid_total pt on pt.employee_id = wa.employee_id
  )
  select
    o.id,
    o.employee_id,
    e.code        as employee_code,
    e.full_name   as employee_name,
    o.assignment_id,
    b.order_id,
    ord.code      as order_code,
    b.op_code     as bundle_code,
    wa.stage_code,
    s.name_ar     as stage_name,
    o.accepted,
    o.rejected,
    o.rework,
    o.amount,
    o.paid_amount,
    /* السلفة اللي بتقع على الإيصال ده: اللي فاضل منها بعد الإيصالات اللي
       قبله، بحد أقصى المتبقي على الإيصال نفسه. */
    public.fn_money(greatest(0, least(
      o.amount - o.paid_amount,
      o.unallocated - o.amount_before
    ))) as advance_applied,
    public.fn_money(greatest(0,
      o.amount - o.paid_amount
      - greatest(0, least(o.amount - o.paid_amount, o.unallocated - o.amount_before))
    )) as open_amount,
    o.receipt_date
  from open_calc o
  join public.work_assignments wa   on wa.id = o.assignment_id
  join public.bundles b             on b.id  = wa.bundle_id
  join public.production_orders ord on ord.id = b.order_id
  left join public.employees e      on e.id  = o.employee_id
  left join public.production_order_stages s
         on s.order_id = b.order_id and s.stage_code = wa.stage_code
  where o.amount - o.paid_amount > 0;
alter view public.v_ui_worker_receipts set (security_invoker = true);
grant select on public.v_ui_worker_receipts to authenticated, service_role;

create or replace view public.v_worker_balances as
  select e.id as employee_id, e.code, e.full_name, e.status,
         public.fn_money(public.fn_worker_due(e.id) + coalesce(p.paid,0)) as earnings_total,
         public.fn_money(public.fn_worker_due(e.id)) as balance
    from public.employees e
    left join lateral (
      select sum(wp.amount) as paid
        from public.worker_payments wp
       where wp.employee_id=e.id and wp.status='active'
    ) p on true;
alter view public.v_worker_balances set (security_invoker = true);
grant select on public.v_worker_balances to authenticated, service_role;

-- The legacy monthly salary batch is serialized per employee and ignores void
-- payments so a corrected payout can be issued again for the same period.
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

  for v_emp in
    select id, full_name from public.employees
     where status = 'active'
     order by id
     for update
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

-- 5. Payroll report excludes void payouts and calculates earnings from the
-- worker's actual pay basis, not only piece-work receipts.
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
             public.fn_money(coalesce((select pd.earned
               from public.fn_period_due(wp.employee_id,
                    coalesce(wp.period_from, p_from),
                    coalesce(wp.period_to, p_to)) pd), 0)) as earnings,
             public.fn_money(wp.amount) as net_paid
      from public.worker_payments wp
      join public.employees e on e.id = wp.employee_id
      join public.financial_accounts a on a.id = wp.account_id
      where wp.status = 'active'
        and wp.payment_date between p_from and p_to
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

-- 6. Supplier purchase idempotency must bind every financially meaningful field.
create or replace function public.rpc_purchase_supplies(
  p_account              uuid,
  p_date                 date,
  p_lines                jsonb,
  p_shipping             numeric default 0,
  p_shipping_description text default null,
  p_order                uuid default null,
  p_supplier             text default null,
  p_notes                text default null,
  p_payment              jsonb default '{}'::jsonb,
  p_key                  text default null,
  p_supplier_id          uuid default null,
  p_paid_now             numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash      text := public.fn_request_hash(jsonb_build_object(
                       'account', p_account, 'date', p_date, 'lines', p_lines,
                       'shipping', p_shipping, 'shipping_description', p_shipping_description,
                       'order', p_order, 'supplier', p_supplier, 'supplier_id', p_supplier_id,
                       'paid_now', p_paid_now, 'notes', p_notes, 'payment', p_payment));
  v_prev      jsonb;
  v_purchase  public.purchases;
  v_wh        uuid := public.fn_warehouse_for('factory_consumables');
  v_line      jsonb;
  v_item      public.items;
  v_qty       numeric;
  v_cost      numeric;
  v_unit      text;
  v_items     numeric := 0;
  v_total     numeric;
  v_method    text := nullif(p_payment ->> 'method', '');
  v_paid      numeric;
  v_sup       public.suppliers;
begin
  perform public.fn_require('inventory.receive');

  if p_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the paying account');
  end if;
  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'pick a date');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;
  if coalesce(p_shipping, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'shipping cannot be negative');
  end if;
  if coalesce(p_shipping, 0) > 0
     and length(btrim(coalesce(p_shipping_description, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a description for the shipping cost');
  end if;

  v_prev := public.fn_replay('rpc_purchase_supplies', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  -- total the lines first so the header can be written in one go
  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty  := coalesce((v_line ->> 'quantity')::numeric, 0);
    v_cost := coalesce((v_line ->> 'unit_cost')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;
    if v_cost < 0 then
      perform public.fn_raise('E_INVALID', 'unit cost cannot be negative');
    end if;
    v_items := v_items + (v_qty * v_cost);
  end loop;

  v_items := public.fn_money(v_items);
  v_total := public.fn_money(v_items + coalesce(p_shipping, 0));
  if v_total <= 0 then
    perform public.fn_raise('E_INVALID', 'the purchase total must be greater than zero');
  end if;

  /* On a credit purchase only the part paid now leaves the till; the rest is a
     debt on the supplier. Cash purchases leave v_paid at the full total, which
     is the behaviour every existing caller already expects. */
  if p_supplier_id is not null then
    select * into v_sup from public.suppliers where id = p_supplier_id;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'supplier not found');
    end if;
    v_paid := public.fn_money(coalesce(p_paid_now, 0));
    if v_paid < 0 then
      perform public.fn_raise('E_INVALID', 'paid now cannot be negative');
    end if;
    if v_paid > v_total then
      perform public.fn_raise('E_INVALID', 'paid now cannot exceed the total');
    end if;
    if v_paid > 0 and p_account is null then
      perform public.fn_raise('E_REQUIRED', 'pick the paying account for the part paid now');
    end if;
  else
    v_paid := v_total;
  end if;

  if v_paid > 0 then
    perform public.fn_assert_funds(p_account, -v_paid);
  end if;

  insert into public.purchases
    (code, purchase_date, supplier, account_id, items_total, shipping,
     shipping_description, production_order_id, notes, method_code, reference_no,
     cheque_due_date, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PUR'), p_date,
     nullif(btrim(coalesce(p_supplier, '')), ''),
     p_account, v_items, public.fn_money(coalesce(p_shipping, 0)),
     case when coalesce(p_shipping, 0) > 0 then btrim(p_shipping_description) end,
     p_order, nullif(btrim(coalesce(p_notes, '')), ''),
     v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p_payment ->> 'reference', '')), '') end,
     case when v_method = 'cheque' then nullif(p_payment ->> 'due_date', '')::date end,
     p_key, v_hash, auth.uid())
  returning * into v_purchase;

  if p_supplier_id is not null then
    update public.purchases
       set supplier_id = p_supplier_id, paid_now = v_paid
     where id = v_purchase.id
     returning * into v_purchase;
  end if;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty  := (v_line ->> 'quantity')::numeric;
    v_cost := coalesce((v_line ->> 'unit_cost')::numeric, 0);

    if nullif(v_line ->> 'item_id', '') is not null then
      select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
      v_unit := v_item.base_unit;
    else
      select * into v_item from public.items
       where lower(btrim(name)) = lower(btrim(v_line ->> 'name')) limit 1;
      if not found then
        v_unit := coalesce(nullif(btrim(coalesce(v_line ->> 'unit', '')), ''), 'قطعة');
        insert into public.items (code, name, category, base_unit, default_cost, created_by)
        values (public.fn_next_code('ITM'), btrim(v_line ->> 'name'),
                coalesce(nullif(v_line ->> 'category', ''), 'other'), v_unit, v_cost, auth.uid())
        returning * into v_item;
      else
        v_unit := v_item.base_unit;
      end if;
    end if;

    insert into public.purchase_lines (purchase_id, item_id, quantity, unit, unit_cost)
    values (v_purchase.id, v_item.id, v_qty, v_unit, v_cost);

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, production_order_id, source_type, source_id, created_by)
    values
      (p_date, 'receipt', 'in', v_item.id, v_wh, v_qty, v_unit,
       v_cost, 'factory', p_order, 'purchase', v_purchase.id, auth.uid());

    update public.items set default_cost = v_cost where id = v_item.id and v_cost > 0;
  end loop;

  if v_paid > 0 then
  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     method_code, reference_no, cheque_due_date, source_type, source_id, created_by)
  values
    (p_account, p_date, 'out', v_paid,
     'مشتريات مستلزمات ' || v_purchase.code,
     v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p_payment ->> 'reference', '')), '') end,
     case when v_method = 'cheque' then nullif(p_payment ->> 'due_date', '')::date end,
     'purchase', v_purchase.id, auth.uid());
  end if;

  -- shipping is a cost in its own right when a description was given
  if coalesce(p_shipping, 0) > 0 then
    perform public.fn_audit('insert', 'purchases', v_purchase.id::text, null,
      jsonb_build_object('shipping', p_shipping,
                         'shipping_description', p_shipping_description));
  end if;

  perform public.fn_audit('insert', 'purchases', v_purchase.id::text, null, to_jsonb(v_purchase));
  perform public.fn_remember('rpc_purchase_supplies', p_key, v_hash, to_jsonb(v_purchase));
  return to_jsonb(v_purchase);
end;
$$;

-- 7. Generic reversal is restricted to unlinked manual cash entries.
create or replace function public.rpc_reverse_financial_transaction(
  p_id uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id', p_id, 'reason', p_reason));
  v_prev jsonb;
  v_orig public.financial_transactions;
  v_row public.financial_transactions;
begin
  perform public.fn_require('account.transaction.reverse');
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  v_prev := public.fn_replay('rpc_reverse_financial_transaction', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  select * into v_orig from public.financial_transactions
   where id = p_id for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'transaction not found');
  end if;

  -- Source-linked movements must be reversed by voiding their source document.
  -- Only unlinked manual entries may use this generic cash-only reversal.
  if v_orig.source_type is distinct from 'manual'
     or v_orig.source_id is not null
     or v_orig.reverses_id is not null then
    perform public.fn_raise('E_SOURCE_LINKED',
      'this movement belongs to a source document; void that document instead');
  end if;

  if exists (select 1 from public.financial_transactions where reverses_id = p_id) then
    perform public.fn_raise('E_ALREADY_REVERSED', 'this transaction was already reversed');
  end if;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, reverses_id, idempotency_key, created_by)
  values
    (v_orig.account_id, current_date,
     case when v_orig.direction = 'in' then 'out' else 'in' end,
     v_orig.amount,
     'عكس: ' || coalesce(v_orig.description, ''),
     'reversal', p_id, p_id, case when p_key is null then null else p_key || ':reverse' end,
     auth.uid())
  returning * into v_row;

  perform public.fn_audit('reverse', 'financial_transactions', p_id::text,
                          to_jsonb(v_orig), to_jsonb(v_row), p_reason);
  v_prev := to_jsonb(v_row);
  perform public.fn_remember('rpc_reverse_financial_transaction', p_key, v_hash, v_prev);
  return v_prev;
end;
$$;

-- 8. A dedicated worker-payment void reverses both the subledger and cash entry.
insert into public.permissions(key, module, description_ar)
values ('worker.payment.void', 'worker', 'إلغاء دفعة عامل')
on conflict (key) do update
set module = excluded.module, description_ar = excluded.description_ar;

insert into public.role_permissions(role_id, permission_key)
select r.id, 'worker.payment.void'
from public.roles r
where r.code in ('factory_manager', 'accountant')
on conflict do nothing;

create or replace function public.rpc_void_worker_payment(
  p_id uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('payment', p_id, 'reason', p_reason));
  v_prev jsonb;
  v_employee uuid;
  v_old public.worker_payments;
  v_new public.worker_payments;
  v_txn public.financial_transactions;
  v_reversal public.financial_transactions;
  v_result jsonb;
begin
  perform public.fn_require('worker.payment.void');
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select employee_id into v_employee
    from public.worker_payments where id = p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'worker payment not found'); end if;
  perform 1 from public.employees where id = v_employee for update;

  v_prev := public.fn_replay('rpc_void_worker_payment', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  select * into v_old from public.worker_payments where id = p_id for update;
  if v_old.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'this worker payment is already void');
  end if;

  select * into v_txn
    from public.financial_transactions
   where source_type in ('worker_payment','salary')
     and source_id = p_id
     and reverses_id is null
   order by created_at desc
   limit 1
   for update;
  if not found then
    perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
      'the original cash movement for this worker payment was not found');
  end if;
  if exists (select 1 from public.financial_transactions where reverses_id = v_txn.id) then
    perform public.fn_raise('E_ALREADY_REVERSED', 'this worker payment movement was already reversed');
  end if;

  update public.worker_payments
     set status = 'void',
         void_reason = btrim(p_reason),
         voided_at = now(),
         voided_by = auth.uid()
   where id = p_id
   returning * into v_new;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, reverses_id, idempotency_key, created_by)
  values
    (v_txn.account_id, current_date,
     case when v_txn.direction = 'in' then 'out' else 'in' end,
     v_txn.amount, 'عكس دفعة عامل: ' || v_old.code,
     'reversal', v_txn.id, v_txn.id,
     case when p_key is null then null else p_key || ':reverse' end,
     auth.uid())
  returning * into v_reversal;

  perform public.fn_audit('void', 'worker_payments', p_id::text,
                          to_jsonb(v_old), to_jsonb(v_new), p_reason);
  v_result := to_jsonb(v_new) || jsonb_build_object('reversal', to_jsonb(v_reversal));
  perform public.fn_remember('rpc_void_worker_payment', p_key, v_hash, v_result);
  return v_result;
end;
$$;

revoke all on function public.rpc_void_worker_payment(uuid, text, text) from public, anon;
grant execute on function public.rpc_void_worker_payment(uuid, text, text) to authenticated, service_role;

commit;
