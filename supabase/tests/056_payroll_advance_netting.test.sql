-- 0128 — السلفة تُخصم من مستحق الفترة ومن سطور تشغيل الرواتب.
--
-- شكل الحالة الحقيقية (EMP0005): إيصال اتخصم منه جزء من السلفة فبقى مقفول،
-- وإيصالات مفتوحة بعده. قبل الإصلاح كان مستحق الفترة بيطلع أكبر من الحقيقي،
-- والتشغيل كان بيوزّع النقد على الإيصال اللي السلفة غطّته أصلًا.
--
-- الأرقام: إيصالات 500 + 400 + 100 = 1,000؛ مسدد على الأول 200؛ سلفة 300.
-- الصافي: 1,000 − 200 − 300 = 500. السلفة بتغطي الـ300 المتبقية على الأول.

begin;
select plan(11);

insert into public.financial_accounts (id, code, name, account_type, opening_balance, allow_negative)
values ('f5600000-0000-0000-0000-000000000001', 'T056_CASH', 'خزنة 056', 'cash', 100000, false);

insert into public.customers (id, code, name)
values ('f5600000-0000-0000-0000-0000000000c1', 'T056_C', 'عميل 056');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values ('f5600000-0000-0000-0000-0000000000e1', 'T056_P1', 'بالقطعة مع سلفة 056', 'خياط', 'active', current_date - 120);

insert into public.production_orders (id, code, customer_id, model, quantity, unit_price, order_date, status)
values ('f5600000-0000-0000-0000-000000000201', 'T056_O', 'f5600000-0000-0000-0000-0000000000c1',
        'موديل 056', 100, 50, current_date, 'open');
insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values ('f5600000-0000-0000-0000-000000000201', 'sew', 'خياطة', 1, 10);
-- إيصال لكل شنطة: الاستلام بيتم للشنطة كاملة مرة واحدة.
insert into public.bundles (id, order_id, op_code, size, quantity, status)
values ('f5600000-0000-0000-0000-000000000211', 'f5600000-0000-0000-0000-000000000201', 'T056_B1', 'm', 50, 'open'),
       ('f5600000-0000-0000-0000-000000000212', 'f5600000-0000-0000-0000-000000000201', 'T056_B2', 'm', 40, 'open'),
       ('f5600000-0000-0000-0000-000000000213', 'f5600000-0000-0000-0000-000000000201', 'T056_B3', 'm', 10, 'open');

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- التشغيل بيمشي على كل الموظفين النشطين، فالسويتة بتعزل موظفيها.
update public.employees set status = 'inactive'
 where id <> 'f5600000-0000-0000-0000-0000000000e1' and status = 'active';

-- ثلاث شنط، استلام لكل واحدة في الشهر الماضي: 500 ثم 400 ثم 100
select public.rpc_assign_bundle('T056_B1', 'sew', 'f5600000-0000-0000-0000-0000000000e1', 't056_a1');
select public.rpc_assign_bundle('T056_B2', 'sew', 'f5600000-0000-0000-0000-0000000000e1', 't056_a2');
select public.rpc_assign_bundle('T056_B3', 'sew', 'f5600000-0000-0000-0000-0000000000e1', 't056_a3');
select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'f5600000-0000-0000-0000-000000000211' and stage_code = 'sew'),
  50, 0, 0, (date_trunc('month', current_date) - interval '1 month')::date + 5, '[]'::jsonb, 't056_r1');
select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'f5600000-0000-0000-0000-000000000212' and stage_code = 'sew'),
  40, 0, 0, (date_trunc('month', current_date) - interval '1 month')::date + 10, '[]'::jsonb, 't056_r2');
select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'f5600000-0000-0000-0000-000000000213' and stage_code = 'sew'),
  10, 0, 0, (date_trunc('month', current_date) - interval '1 month')::date + 15, '[]'::jsonb, 't056_r3');

create temp table t056 as
  select r.id, r.amount,
         row_number() over (order by r.receipt_date, r.id) as n
    from public.work_receipts r
    join public.work_assignments wa on wa.id = r.assignment_id
   where wa.employee_id = 'f5600000-0000-0000-0000-0000000000e1';

-- 200 نقدًا على أول إيصال، ثم سلفة 300 بلا تخصيص
select public.rpc_pay_worker('f5600000-0000-0000-0000-0000000000e1', 200,
  'f5600000-0000-0000-0000-000000000001',
  (date_trunc('month', current_date) - interval '1 month')::date + 20,
  jsonb_build_array(jsonb_build_object('receipt_id', (select id from t056 where n = 1), 'amount', 200)),
  'دفعة على الأول 056', 't056_pay1');

select public.rpc_pay_worker('f5600000-0000-0000-0000-0000000000e1', 300,
  'f5600000-0000-0000-0000-000000000001',
  (date_trunc('month', current_date) - interval '1 month')::date + 21,
  '[]'::jsonb, 'سلفة 056', 't056_adv');

-- ------------------------------------------------------------- المستحق
select is(
  (select due from public.fn_period_due('f5600000-0000-0000-0000-0000000000e1',
     (date_trunc('month', current_date) - interval '1 month')::date,
     (date_trunc('month', current_date) - interval '1 day')::date)),
  500::numeric(14,2),
  'مستحق الفترة بيخصم السلفة: 1,000 − 200 − 300 = 500');

select is(
  (select earned from public.fn_period_due('f5600000-0000-0000-0000-0000000000e1',
     (date_trunc('month', current_date) - interval '1 month')::date,
     (date_trunc('month', current_date) - interval '1 day')::date)),
  1000::numeric(14,2),
  'الأجر المسجّل في الفترة 1,000');

select is(
  (select already_paid from public.fn_period_due('f5600000-0000-0000-0000-0000000000e1',
     (date_trunc('month', current_date) - interval '1 month')::date,
     (date_trunc('month', current_date) - interval '1 day')::date)),
  500::numeric(14,2),
  'المدفوع على الفترة = 200 تخصيص + 300 سلفة');

select is(
  public.fn_receipt_advance((select id from t056 where n = 1)),
  300::numeric(14,2),
  'نصيب السلفة من الإيصال الأول 300');

select is(
  public.fn_receipt_advance((select id from t056 where n = 2)),
  0::numeric(14,2),
  'الإيصال التاني مالوش نصيب من السلفة');

select is(
  (select count(*)
     from public.v_ui_worker_receipts v
    where v.employee_id = 'f5600000-0000-0000-0000-0000000000e1'
      and v.advance_applied <> public.fn_receipt_advance(v.id)),
  0::bigint,
  'الـview والدالة بيتفقوا على نصيب السلفة صف بصف');

select is(
  (select count(*)
     from public.v_ui_worker_receipts v
    where v.employee_id = 'f5600000-0000-0000-0000-0000000000e1'
      and v.open_amount <> v.amount - v.paid_amount - v.advance_applied),
  0::bigint,
  'المتبقي في الـview = المبلغ − المسدد − السلفة');

-- ------------------------------------------------------------- التشغيل
select lives_ok(
  $$ select public.rpc_post_monthly_salaries(
       (date_trunc('month', current_date) - interval '1 month')::date,
       'f5600000-0000-0000-0000-000000000001', 't056_run') $$,
  'تشغيل الشهر بيكتمل');

select is(
  (select coalesce(sum(a.amount), 0) from public.worker_payment_allocations a
     join public.worker_payments p on p.id = a.payment_id
    where p.employee_id = 'f5600000-0000-0000-0000-0000000000e1' and p.status = 'active'
      and a.receipt_id = (select id from t056 where n = 1)),
  200::numeric(14,2),
  'التشغيل ما بيحطش نقد على الإيصال اللي السلفة غطّته');

select is(
  (select coalesce(sum(a.amount), 0) from public.worker_payment_allocations a
     join public.worker_payments p on p.id = a.payment_id
    where p.employee_id = 'f5600000-0000-0000-0000-0000000000e1' and p.status = 'active'
      and a.receipt_id in (select id from t056 where n in (2, 3))),
  500::numeric(14,2),
  'التشغيل بيوزّع الـ500 على الإيصالات المفتوحة فعليًا');

select is(
  public.fn_worker_due('f5600000-0000-0000-0000-0000000000e1'),
  0::numeric(14,2),
  'ما فيش مستحق متبقي بعد السلفة والتشغيل');

select * from finish();
rollback;
