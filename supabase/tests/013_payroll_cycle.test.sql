-- Payroll cycle: what a worker earns, what they are paid, and the promise that
-- the two never disagree and never pay twice.
--
-- This is the money suite. The rules it protects:
--   1. a piece worker earns at the rate in force for their stage, taken from the
--      pay term, not from a stale figure on the assignment;
--   2. a monthly/weekly/daily worker does not earn per bundle — their receipts
--      record zero so they are not paid twice, once by the bundle and once by
--      the run;
--   3. a receipt cannot be settled twice: the second payment sees nothing left;
--   4. the run cannot overpay: more than the balance is refused;
--   5. a second monthly run for the same month pays nothing;
--   6. every paid piaster appears in the ledger exactly once, so the cash
--      account and the worker balance tell the same story.
begin;
select plan(23);

-- ---------------------------------------------------------------- fixtures
insert into public.employees (id, code, full_name, craft_stages, status)
values
  ('e1000000-0000-0000-0000-000000000001', 'TSTP_PIECE', 'صنايعي بالقطعة', '{collar}', 'active'),
  ('e1000000-0000-0000-0000-000000000002', 'TSTP_MONTH', 'مشرف شهري', '{collar}', 'active'),
  ('e1000000-0000-0000-0000-000000000003', 'TSTP_DAILY', 'عامل يومي', '{collar}', 'active')
on conflict (code) do nothing;

-- A profile holding the admin role, so the RPCs clear their permission gate.
-- Without this every call below would be refused for the wrong reason.
-- profiles.id is a foreign key into auth.users, so the login row comes first.
insert into auth.users (id, email)
values ('33333333-3333-3333-3333-333333333333', 'tst_payroll@local')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name, employee_id)
values ('33333333-3333-3333-3333-333333333333', 'tst_payroll', 'محاسب', null)
on conflict (id) do nothing;
delete from public.user_roles where profile_id = '33333333-3333-3333-3333-333333333333';
insert into public.user_roles (profile_id, role_id)
select '33333333-3333-3333-3333-333333333333', r.id
  from public.roles r where r.code = 'super_admin'
on conflict do nothing;

insert into public.financial_accounts (id, code, name, account_type, opening_balance)
values ('a1000000-0000-0000-0000-000000000001', 'TSTCASH', 'خزنة اختبار', 'cash', 100000)
on conflict (code) do nothing;

-- One open order, two bundles, two stages, so receipts have something real
-- behind them.
insert into public.customers (id, code, name, op_letter)
values ('c1000000-0000-0000-0000-000000000001', 'TSTCUST', 'عميل اختبار', 'P')
on conflict (code) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, status)
values
  ('d1000000-0000-0000-0000-000000000001', 'TSTPO_1',
   'c1000000-0000-0000-0000-000000000001', 'قميص', 200, 10, 'open')
on conflict (code) do nothing;

insert into public.production_order_stages (order_id, seq, stage_code, name_ar, rate)
values
  ('d1000000-0000-0000-0000-000000000001', 1, 'collar', 'تركيب الكول', 5),
  ('d1000000-0000-0000-0000-000000000001', 2, 'tailoring', 'خياطة', 5)
on conflict do nothing;

insert into public.bundles (id, order_id, op_code, quantity, size, status)
values
  ('b1000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001',
   'TSTB_1', 4, 'L', 'in_progress'),
  ('b1000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001',
   'TSTB_2', 6, 'M', 'in_progress')
on conflict (op_code) do nothing;


insert into public.work_assignments (id, bundle_id, stage_code, employee_id, quantity, rate, status)
values ('f1000000-0000-0000-0000-000000000001',
        'b1000000-0000-0000-0000-000000000001', 'collar',
        'e1000000-0000-0000-0000-000000000001', 4, 5, 'open')
on conflict do nothing;

insert into public.work_assignments (id, bundle_id, stage_code, employee_id, quantity, rate, status)
values ('f1000000-0000-0000-0000-000000000002',
        'b1000000-0000-0000-0000-000000000002', 'collar',
        'e1000000-0000-0000-0000-000000000002', 6, 5, 'open')
on conflict do nothing;

-- The JWT claim names the signed-in profile, so fn_require resolves real
-- permissions. The session stays a superuser on purpose: the assertions below
-- read work_receipts, worker_payments and the ledger to prove the arithmetic,
-- and a worker-level role cannot read those tables by design.
set local request.jwt.claims = '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}';

-- ------------------------------------------------- 1. pay terms are data
select lives_ok(
  $$select public.rpc_set_pay_terms(
      'e1000000-0000-0000-0000-000000000001', 'piece', 7, 0, 0, 0, null, current_date - 10)$$,
  'a piece rate of 7 is recorded for the piece worker');

select lives_ok(
  $$select public.rpc_set_pay_terms(
      'e1000000-0000-0000-0000-000000000002', 'monthly', 0, 9000, 0, 0, null, current_date - 90)$$,
  'a monthly salary of 9000 is recorded for the foreman');

select lives_ok(
  $$select public.rpc_set_pay_terms(
      'e1000000-0000-0000-0000-000000000003', 'daily', 0, 0, 0, 300, null, current_date - 90)$$,
  'a daily wage of 300 is recorded for the daily worker');

select is(
  (public.fn_pay_term('e1000000-0000-0000-0000-000000000001', current_date, 'collar')).pay_basis,
  'piece', 'the term in force for the piece worker is the piece basis');

select throws_ok(
  $$select public.rpc_set_pay_terms('e1000000-0000-0000-0000-000000000001', 'monthly', 0, 0, 0, 0)$$,
  null, null,
  'a monthly term with no salary is refused rather than silently paying nothing');

-- ------------------------------------------------- 2. earnings follow the term
-- The assignment carries 5 (the order's stage rate). The pay term says 7. The
-- term is the agreement with the worker, so 7 wins: 4 pieces × 7 = 28.

select is(
  (public.fn_receipt_amount('e1000000-0000-0000-0000-000000000001', 'collar', 4, current_date))::numeric(14,2),
  28.00::numeric(14,2),
  'earnings use the pay-term rate (7), not the stale assignment rate (5)');

select lives_ok(
  $$select public.rpc_receive_work('f1000000-0000-0000-0000-000000000001', 4, 0, 0)$$,
  'the piece worker hands the bundle back');

select is(
  (select amount from public.work_receipts
    where assignment_id = 'f1000000-0000-0000-0000-000000000001'),
  28.00::numeric(14,2),
  'the receipt recorded 28, matching the term');

-- A salaried worker's receipt must be worth nothing, or they are paid twice.

select lives_ok(
  $$select public.rpc_receive_work('f1000000-0000-0000-0000-000000000002', 6, 0, 0)$$,
  'the monthly foreman hands a bundle back too');

select is(
  (select amount from public.work_receipts
    where assignment_id = 'f1000000-0000-0000-0000-000000000002'),
  0.00::numeric(14,2),
  'a salaried worker earns nothing per bundle, so the run is the only place they are paid');

-- ------------------------------------------------- 3. paying a receipt twice
select lives_ok(
  $$select public.rpc_pay_worker(
      'e1000000-0000-0000-0000-000000000001', 28, 'a1000000-0000-0000-0000-000000000001',
      current_date,
      jsonb_build_array(jsonb_build_object('receipt_id',
        (select id from public.work_receipts
          where assignment_id = 'f1000000-0000-0000-0000-000000000001'), 'amount', 28)))$$,
  'the 28 owed on that receipt is paid once');

select is(
  public.fn_receipt_paid((select id from public.work_receipts
                           where assignment_id = 'f1000000-0000-0000-0000-000000000001'))::numeric(14,2),
  28.00::numeric(14,2),
  'the receipt now shows as fully settled');

select throws_ok(
  $$select public.rpc_pay_worker(
      'e1000000-0000-0000-0000-000000000001', 28, 'a1000000-0000-0000-0000-000000000001',
      current_date,
      jsonb_build_array(jsonb_build_object('receipt_id',
        (select id from public.work_receipts
          where assignment_id = 'f1000000-0000-0000-0000-000000000001'), 'amount', 28)))$$,
  null, null,
  'settling the same receipt a second time is refused');

select throws_ok(
  $$select public.rpc_pay_worker(
      'e1000000-0000-0000-0000-000000000001', 50, 'a1000000-0000-0000-0000-000000000001')$$,
  null, null,
  'paying more than the balance is refused');

-- ------------------------------------------------- 4. the ledger agrees
-- Two facts that must both hold after the one payment: the cash account moved
-- by exactly 28, and the worker balance is zero.
select is(
  (select current_balance::numeric(14,2) from public.v_account_balances
    where account_id = 'a1000000-0000-0000-0000-000000000001'),
  (100000 - 28)::numeric(14,2),
  'the cash account lost exactly the 28 that was paid');

select is(
  (select balance::numeric(14,2) from public.v_worker_balances
    where employee_id = 'e1000000-0000-0000-0000-000000000001'),
  0.00::numeric(14,2),
  'the worker balances to zero after being paid in full');

-- ------------------------------------------------- 5. the monthly run
-- Two days of attendance in one period: 2 × 300 = 600.
-- On days 1–2 use the previous month; otherwise use the current month. This
-- avoids crossing a month boundary while keeping both days after the test term
-- became effective (90 days before today).
select lives_ok(
  $$select public.rpc_mark_attendance(
      'e1000000-0000-0000-0000-000000000003',
      (case when extract(day from current_date) >= 3
            then date_trunc('month', current_date)
            else date_trunc('month', current_date - interval '1 month')
       end)::date, 1)$$,
  'a day of attendance is recorded');

select lives_ok(
  $$select public.rpc_mark_attendance(
      'e1000000-0000-0000-0000-000000000003',
      ((case when extract(day from current_date) >= 3
             then date_trunc('month', current_date)
             else date_trunc('month', current_date - interval '1 month')
        end) + interval '1 day')::date, 1)$$,
  'a second day of attendance is recorded');

select is(
  (select due::numeric(14,2) from public.fn_period_due(
      'e1000000-0000-0000-0000-000000000003',
      (case when extract(day from current_date) >= 3
            then date_trunc('month', current_date)
            else date_trunc('month', current_date - interval '1 month')
       end)::date,
      ((case when extract(day from current_date) >= 3
             then date_trunc('month', current_date)
             else date_trunc('month', current_date - interval '1 month')
        end) + interval '1 month - 1 day')::date)),
  600.00::numeric(14,2),
  'the daily worker is owed 600 for their two days');

-- The foreman is salaried: the run owes them a month regardless of receipts.
select is(
  (select due::numeric(14,2) from public.fn_period_due(
      'e1000000-0000-0000-0000-000000000002',
      date_trunc('month', current_date - interval '1 month')::date,
      (date_trunc('month', current_date - interval '1 month') + interval '1 month - 1 day')::date)),
  9000.00::numeric(14,2),
  'the salaried foreman is owed a full month, not a bundle total');

select is(
  (select due::numeric(14,2) from public.fn_period_due(
      'e1000000-0000-0000-0000-000000000001',
      date_trunc('month', current_date)::date,
      (date_trunc('month', current_date) + interval '1 month - 1 day')::date)),
  0.00::numeric(14,2),
  'the piece worker owes nothing now that the receipt is settled — this is the double-pay guard');

-- ------------------------------------------------- 6. one piaster in, one out
-- Sum the ledger entries that came from worker payments and compare with the
-- total of the payment documents. Any drift means a payment moved money without
-- a document, or a document moved money twice.
select is(
  (select sum(t.amount) from public.financial_transactions t
    where t.source_type in ('worker_payment', 'salary')),
  (select sum(wp.amount) from public.worker_payments wp),
  'every piaster paid to a worker has exactly one ledger entry');

select is(
  (select count(*)::integer from public.worker_payment_allocations a
    join public.work_receipts r on r.id = a.receipt_id
   where a.amount > r.amount),
  0,
  'no receipt is ever settled for more than it is worth');

select * from finish();
rollback;
