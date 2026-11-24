-- =============================================================================
-- 0045 — how a worker is paid, and how a payment settles what was earned
--
-- Two problems this fixes, both of them money bugs.
--
-- 1. The worker screen has always read `pay_basis`, `monthly_salary`,
--    `weekly_salary`, `piece_rate`, `stage_key` and `effective_from` from a
--    `pay_rates` relation. No such table or column has ever existed in this
--    schema. The wage panel therefore rendered nothing, and the only way an
--    amount reached a worker was the per-bundle rate copied onto
--    `work_assignments` at assignment time. A monthly-salaried foreman could
--    not be recorded at all.
--
-- 2. `worker_payments` recorded a period but nothing tied the payment to the
--    receipts it settled. `v_worker_balances` then computed
--    `sum(receipts.amount) - sum(payments.amount)`. Two problems follow:
--
--      a. Posting the same month twice produced two payments and a negative
--         balance, because the second run only checked `period_from/period_to`
--         equality — a hand-made payment with a different period left the
--         monthly run free to pay the same earnings again.
--
--      b. A monthly-paid worker earns by the month, not by the bundle, so
--         receipts could not be the source of what they are owed at all.
--
-- The model here is the one the receivable side already uses: a payment is the
-- document, and `worker_payment_allocations` says which earnings it settles. A
-- receipt can be allocated only up to its amount, and never twice. That makes
-- "already paid" a property of the data rather than of a period query.
--
-- Rates are data, like tax codes. `employee_pay_terms` holds the current and
-- historical terms with an effective date; the assignment picks the rate in
-- force on the assignment date. Nothing is hardcoded per country or per trade.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Pay terms
--
-- One row per employee per effective date. `stage_key` null means the term
-- applies to every stage the worker touches; a non-null value targets one
-- stage, which is how a polisher gets a different rate for a different
-- operation on the same bundle.
-- -----------------------------------------------------------------------------
create table if not exists public.employee_pay_terms (
  id             uuid primary key default gen_random_uuid(),
  employee_id    uuid not null references public.employees (id) on delete cascade,
  pay_basis      text not null check (pay_basis in ('piece', 'monthly', 'weekly', 'daily')),
  stage_key      text,
  piece_rate     numeric(14,2) not null default 0 check (piece_rate >= 0),
  monthly_salary numeric(14,2) not null default 0 check (monthly_salary >= 0),
  weekly_salary  numeric(14,2) not null default 0 check (weekly_salary >= 0),
  daily_wage     numeric(14,2) not null default 0 check (daily_wage >= 0),
  effective_from date not null default current_date,
  notes          text,
  created_by     uuid,
  created_at     timestamptz not null default now(),
  unique (employee_id, effective_from, stage_key)
);

create index if not exists employee_pay_terms_emp_idx
  on public.employee_pay_terms (employee_id, effective_from desc);

comment on table public.employee_pay_terms is
  'أجر الصنايعي بمرور الوقت. القطعة بتتحسب وقت التسليم من السعر الساري، '
  'والشهري/الأسبوعي/اليومي بتتحسب في تشغيل الرواتب من الشروط دي.';

-- The term in force for an employee on a given date, for one stage. A
-- stage-specific term wins over the general one; otherwise the latest term
-- dated on or before p_on applies.
create or replace function public.fn_pay_term(
  p_employee uuid,
  p_on       date,
  p_stage    text default null
)
returns public.employee_pay_terms
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select t.*
    from public.employee_pay_terms t
   where t.employee_id = p_employee
     and t.effective_from <= coalesce(p_on, current_date)
     and (t.stage_key is null or t.stage_key = p_stage)
   order by (t.stage_key is not null) desc,  -- stage-specific first
            t.effective_from desc
   limit 1;
$$;

-- -----------------------------------------------------------------------------
-- 2. Allocations: which earnings a payment settled
-- -----------------------------------------------------------------------------
create table if not exists public.worker_payment_allocations (
  id         uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.worker_payments (id) on delete cascade,
  receipt_id uuid not null references public.work_receipts (id) on delete cascade,
  amount     numeric(14,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  unique (payment_id, receipt_id)
);

create index if not exists worker_payment_alloc_receipt_idx
  on public.worker_payment_allocations (receipt_id);

-- How much of a receipt has already been settled. Summed, never stored, for the
-- same reason account balances are never stored: a stored counter drifts the
-- first time a payment is reversed.
create or replace function public.fn_receipt_paid(p_receipt uuid)
returns numeric
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(sum(a.amount), 0)
    from public.worker_payment_allocations a
   where a.receipt_id = p_receipt;
$$;

-- -----------------------------------------------------------------------------
-- 3. Setting a term
-- -----------------------------------------------------------------------------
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

-- -----------------------------------------------------------------------------
-- 4. Receipts pay the piece rate in force at receipt time
--
-- This replaces the blind `accepted * assignment.rate`. The assignment rate
-- stays as the figure agreed when the bundle was handed out — it is what the
-- foreman quoted — but if a pay term says otherwise for that stage, the term
-- wins. Without this, correcting a rate never reached work already handed out.
-- -----------------------------------------------------------------------------
create or replace function public.fn_receipt_amount(
  p_employee uuid,
  p_stage    text,
  p_accepted integer,
  p_on       date
)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term  public.employee_pay_terms;
  v_rate  numeric;
begin
  v_term := public.fn_pay_term(p_employee, p_on, p_stage);

  /* A monthly/weekly/daily worker is not paid per bundle at all, so a receipt
     must not create a piece earning for them — that would pay them twice, once
     by the bundle and once by the run. Their pay arrives from the payroll run
     against their term. */
  if v_term.id is not null and v_term.pay_basis in ('monthly', 'weekly', 'daily') then
    return 0;
  end if;

  if v_term.id is not null and v_term.pay_basis = 'piece' and v_term.piece_rate > 0 then
    v_rate := v_term.piece_rate;
  else
    select wa.rate into v_rate
      from public.work_assignments wa
     where wa.employee_id = p_employee
       and wa.stage_code = p_stage
     order by wa.assigned_at desc
     limit 1;
  end if;

  return public.fn_money(coalesce(p_accepted, 0) * coalesce(v_rate, 0));
end;
$$;

comment on function public.fn_receipt_amount(uuid, text, integer, date) is
  'أجر القطعة للسطر: سعر الشرط الساري لو موجود، وإلا السعر المتفق عليه وقت التسليم. '
  'الصنايعي الشهري بيرجع صفر لأن قبضه بييجي من تشغيل الرواتب.';

-- -----------------------------------------------------------------------------
-- 5. rpc_pay_worker: pay a worker and allocate to the receipts it settles
--
-- p_receipts is a jsonb array of {receipt_id, amount}. When it is empty the
-- payment is a pure advance: it is recorded and reduces the balance, but it
-- settles nothing, so no receipt is marked paid. That is deliberate — an
-- advance is money out with nothing behind it yet.
-- -----------------------------------------------------------------------------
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
                     'receipts', coalesce(p_receipts, '[]'::jsonb)));
  v_prev    jsonb;
  v_row     public.worker_payments;
  v_line    jsonb;
  v_amount  numeric := public.fn_money(coalesce(p_amount, 0));
  v_alloc   numeric := 0;
  v_left    numeric;
  v_open    numeric;
begin
  perform public.fn_require('worker.payment.create');

  v_prev := public.fn_replay('rpc_pay_worker', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'the payment must be more than zero');
  end if;

  /* Never pay more than is owed. The balance is earned minus paid, exactly as
     the screen shows it, so an overpayment is refused here rather than being
     discovered as a negative balance later. */
  select coalesce(sum(wr.amount), 0) - coalesce((
           select sum(wp.amount) from public.worker_payments wp
            where wp.employee_id = p_employee), 0)
    into v_open
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = p_employee;

  if v_amount > v_open + 0.005 then
    perform public.fn_raise('E_OVERPAY',
      'the payment is more than what this worker is owed (' || v_open || ')');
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
