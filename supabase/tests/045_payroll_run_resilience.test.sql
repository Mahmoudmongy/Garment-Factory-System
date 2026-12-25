-- 0113 — تشغيل الرواتب مع دفعات يدوية/سلف + بوابة الصنايعي.
--
-- يعيد إنتاج المشكلات الثلاث ثم يثبت الإصلاح:
--   R1) راتب شهري مدفوع يدويًا بالكامل لا يجعل التشغيل يفشل، ولا يُدفع مرتين.
--   R2) صنايعي قطعة عليه سلفة: التشغيل يدفع الفرق فقط (least(period, due)).
--   R3) بوابة الصنايعي تُظهر المستحق الحقيقي للشهري (basis-aware).
--   + فشل موظف واحد (نقدية غير كافية) لا يُسقط التشغيل كله.

begin;
select plan(13);

-- ---------------------------------------------------------------- fixtures
insert into public.financial_accounts (id, code, name, account_type, opening_balance, allow_negative)
values
  ('e6600000-0000-0000-0000-000000000001', 'T045_CASH', 'خزنة 045', 'cash', 100000, false),
  ('e6600000-0000-0000-0000-000000000002', 'T045_EMPTY', 'خزنة فارغة 045', 'cash', 0, false);

insert into public.customers (id, code, name)
values ('e6600000-0000-0000-0000-0000000000c1', 'T045_C', 'عميل 045');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values
  ('e6600000-0000-0000-0000-0000000000e1', 'T045_M1', 'شهري مسدد جزئي', 'خياط', 'active', current_date - 120),
  ('e6600000-0000-0000-0000-0000000000e2', 'T045_M2', 'شهري مسدد يدوي', 'خياط', 'active', current_date - 120),
  ('e6600000-0000-0000-0000-0000000000e3', 'T045_P1', 'بالقطعة مع سلفة', 'خياط', 'active', current_date - 120);

insert into public.employee_pay_terms (employee_id, pay_basis, monthly_salary, effective_from)
values
  ('e6600000-0000-0000-0000-0000000000e1', 'monthly', 3000, date_trunc('month', current_date) - interval '2 month'),
  ('e6600000-0000-0000-0000-0000000000e2', 'monthly', 3000, date_trunc('month', current_date) - interval '2 month');

insert into public.production_orders (id, code, customer_id, model, quantity, unit_price, order_date, status)
values ('e6600000-0000-0000-0000-000000000201', 'T045_O', 'e6600000-0000-0000-0000-0000000000c1', 'موديل 045', 10, 50, current_date, 'open');
insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values ('e6600000-0000-0000-0000-000000000201', 'sew', 'خياطة', 1, 10);
insert into public.bundles (id, order_id, op_code, size, quantity, status)
values ('e6600000-0000-0000-0000-000000000211', 'e6600000-0000-0000-0000-000000000201', 'T045_B1', 'm', 10, 'open');

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- isolate the run to this suite's employees
update public.employees set status = 'inactive'
 where id not in ('e6600000-0000-0000-0000-0000000000e1',
                  'e6600000-0000-0000-0000-0000000000e2',
                  'e6600000-0000-0000-0000-0000000000e3')
   and status = 'active';

-- piece worker: 100 earned last month, 40 advance (unallocated)
select public.rpc_assign_bundle('T045_B1', 'sew',
  'e6600000-0000-0000-0000-0000000000e3', 't045_assign');
select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'e6600000-0000-0000-0000-000000000211' and stage_code = 'sew'),
  10, 0, 0, (date_trunc('month', current_date) - interval '1 month')::date + 14,
  '[]'::jsonb, 't045_recv');
select public.rpc_pay_worker('e6600000-0000-0000-0000-0000000000e3', 40,
  'e6600000-0000-0000-0000-000000000001',
  (date_trunc('month', current_date) - interval '1 month')::date + 20,
  '[]'::jsonb, 'سلفة 045', 't045_adv');

-- monthly worker M2 paid manually in full (no period)
select public.rpc_pay_worker('e6600000-0000-0000-0000-0000000000e2',
  public.fn_worker_due('e6600000-0000-0000-0000-0000000000e2'),
  'e6600000-0000-0000-0000-000000000001', current_date, '[]'::jsonb,
  'سداد يدوي 045', 't045_m2');

create temp table t045_state as
  select public.fn_worker_due('e6600000-0000-0000-0000-0000000000e1') as m1_due_before;

-- ---------------------------------------------------------------- R1 + R2
select lives_ok(
  $$ select public.rpc_post_monthly_salaries(
       (date_trunc('month', current_date) - interval '1 month')::date,
       'e6600000-0000-0000-0000-000000000001', 't045_run1') $$,
  'R1/R2: the monthly run completes instead of raising E_OVERPAY');

select is(
  (public.rpc_post_monthly_salaries(
     (date_trunc('month', current_date) - interval '1 month')::date,
     'e6600000-0000-0000-0000-000000000001', 't045_run1b') ->> 'employees')::int,
  0,
  'a repeated run creates no second payment');

select is(
  (select coalesce(sum(amount), 0) from public.worker_payments
    where employee_id = 'e6600000-0000-0000-0000-0000000000e1' and status = 'active'),
  3000::numeric(14,2),
  'M1 receives exactly the period amount (3000)');

select is(
  (select count(*) from public.worker_payments
    where employee_id = 'e6600000-0000-0000-0000-0000000000e2' and status = 'active'),
  1::bigint,
  'M2 keeps only the manual payout — no double pay');

select is(
  (select coalesce(sum(amount), 0) from public.worker_payments
    where employee_id = 'e6600000-0000-0000-0000-0000000000e3' and status = 'active'),
  100::numeric(14,2),
  'P1 total paid = 40 advance + 60 from the run');

select is(
  (select coalesce(sum(a.amount), 0) from public.worker_payment_allocations a
     join public.worker_payments p on p.id = a.payment_id
    where p.employee_id = 'e6600000-0000-0000-0000-0000000000e3' and p.status = 'active'),
  60::numeric(14,2),
  'the run settles only the unpaid 60 of the receipt');

select is(
  public.fn_worker_due('e6600000-0000-0000-0000-0000000000e3'),
  0::numeric(14,2),
  'P1 has nothing left due after advance + run');

select is(
  public.fn_worker_due('e6600000-0000-0000-0000-0000000000e1'),
  ((select m1_due_before from t045_state) - 3000::numeric)::numeric(14,2),
  'M1 due fell by exactly the period amount');

-- ---------------------------------------------------------------- R3
insert into auth.users (id, email)
values ('e6600000-0000-0000-0000-0000000000f1', 't045_m1@test.local');
insert into public.profiles (id, employee_id, username, display_name, is_active)
values ('e6600000-0000-0000-0000-0000000000f1',
        'e6600000-0000-0000-0000-0000000000e1', 't045_m1', 'شهري 045', true);

set local request.jwt.claims = '{"sub":"e6600000-0000-0000-0000-0000000000f1","role":"authenticated"}';

select is(
  (public.rpc_my_pay_summary() ->> 'remaining_due')::numeric(14,2),
  ((select m1_due_before from t045_state) - 3000::numeric)::numeric(14,2),
  'R3: the salaried portal shows the real remaining due, not zero');

select is(
  (public.rpc_my_pay_summary() ->> 'paid_total')::numeric(14,2),
  3000::numeric(14,2),
  'R3: the portal reports the amount actually paid');

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- resilience
select lives_ok(
  $$ select public.rpc_post_monthly_salaries(
       (date_trunc('month', current_date) - interval '2 month')::date,
       'e6600000-0000-0000-0000-000000000002', 't045_run_empty') $$,
  'an unfunded employee does not abort the whole run');

select is(
  (public.rpc_post_monthly_salaries(
     (date_trunc('month', current_date) - interval '2 month')::date,
     'e6600000-0000-0000-0000-000000000002', 't045_run_empty2') ->> 'failed')::int,
  1,
  'the failure is reported per employee');

select is(
  (public.rpc_post_monthly_salaries(
     (date_trunc('month', current_date) - interval '2 month')::date,
     'e6600000-0000-0000-0000-000000000002', 't045_run_empty3') ->> 'employees')::int,
  0,
  'no payment is recorded when the account cannot fund it');

select * from finish();
rollback;
