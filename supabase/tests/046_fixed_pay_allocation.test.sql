-- 0114 — توزيع الأجر الثابت على الأوامر بنسبة القطع + الاحتساب النسبي.
--
-- قرار المالك:
--   1) الأجر الشهري/الأسبوعي/اليومي الثابت يُحمّل على أوامر الإنتاج بنسبة
--      عدد القطع المنجزة في الشهر.
--   2) تغيير الراتب وسط الشهر يُحتسب بالنسب (أيام قبل/بعد التغيير).

begin;
select plan(9);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- نعزل اختبار التكلفة عن أي شروط أجر أخرى موجودة في بيانات البذرة.
delete from public.employee_pay_terms;

-- ---------------------------------------------------------------- allocation
insert into public.customers (id, code, name)
values ('f0000000-0000-0000-0000-0000000000c1', 'T046_C', 'عميل 046');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values ('f0000000-0000-0000-0000-0000000000e1', 'T046_M',
        'شهري توزيع 046', 'مشرف', 'active', date '2020-02-01');

insert into public.employee_pay_terms (employee_id, pay_basis, monthly_salary, effective_from)
values ('f0000000-0000-0000-0000-0000000000e1', 'monthly', 29000, date '2020-02-01');

insert into public.production_orders (id, code, customer_id, model, quantity, unit_price, order_date, status)
values
  ('f0000000-0000-0000-0000-000000000101', 'T046_O1',
   'f0000000-0000-0000-0000-0000000000c1', 'موديل 1000', 1000, 0, date '2020-02-05', 'open'),
  ('f0000000-0000-0000-0000-000000000102', 'T046_O2',
   'f0000000-0000-0000-0000-0000000000c1', 'موديل 100', 100, 0, date '2020-02-05', 'open');

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values
  ('f0000000-0000-0000-0000-000000000101', 'sew', 'خياطة', 1, 0),
  ('f0000000-0000-0000-0000-000000000102', 'sew', 'خياطة', 1, 0);

insert into public.bundles (id, order_id, op_code, size, quantity, status)
values
  ('f0000000-0000-0000-0000-000000000111', 'f0000000-0000-0000-0000-000000000101', 'T046_B1', 'm', 1000, 'in_progress'),
  ('f0000000-0000-0000-0000-000000000112', 'f0000000-0000-0000-0000-000000000102', 'T046_B2', 'm', 100, 'in_progress');

insert into public.work_assignments (id, bundle_id, employee_id, stage_code, quantity, rate)
values
  ('f0000000-0000-0000-0000-000000000121', 'f0000000-0000-0000-0000-000000000111',
   'f0000000-0000-0000-0000-0000000000e1', 'sew', 1000, 0),
  ('f0000000-0000-0000-0000-000000000122', 'f0000000-0000-0000-0000-000000000112',
   'f0000000-0000-0000-0000-0000000000e1', 'sew', 100, 0);

insert into public.work_receipts (assignment_id, accepted, rejected, amount, receipt_date)
values
  ('f0000000-0000-0000-0000-000000000121', 1000, 0, 0, date '2020-02-20'),
  ('f0000000-0000-0000-0000-000000000122', 100, 0, 0, date '2020-02-20');

select is(
  (select wages from public.fn_order_costs(date '2020-02-01', date '2020-02-29')
    where order_id = 'f0000000-0000-0000-0000-000000000101'),
  26363.64::numeric(14,2),
  'أمر 1000 من 1100 يأخذ 90.91% من أجر الشهر (26363.64)');

select is(
  (select wages from public.fn_order_costs(date '2020-02-01', date '2020-02-29')
    where order_id = 'f0000000-0000-0000-0000-000000000102'),
  2636.36::numeric(14,2),
  'أمر 100 من 1100 يأخذ 9.09% من أجر الشهر (2636.36)');

select is(
  (select sum(wages) from public.fn_order_costs(date '2020-02-01', date '2020-02-29')),
  29000.00::numeric(14,2),
  'مجموع الحصص يساوي أجر الشهر كاملًا');

select is(
  (select total_cost from public.fn_order_costs(date '2020-02-01', date '2020-02-29')
    where order_id = 'f0000000-0000-0000-0000-000000000101'),
  (select wages from public.fn_order_costs(date '2020-02-01', date '2020-02-29')
    where order_id = 'f0000000-0000-0000-0000-000000000101'),
  'الأجر الثابت يدخل التكلفة الكلية للأمر');

-- ---------------------------------------------------------------- proration
insert into public.employees (id, code, full_name, job_title, status, start_date)
values
  ('f0000000-0000-0000-0000-0000000000e2', 'T046_MP', 'شهري تغيير', 'خياط', 'active', date '2020-03-01'),
  ('f0000000-0000-0000-0000-0000000000e3', 'T046_WP', 'أسبوعي تغيير', 'خياط', 'active', date '2020-03-01'),
  ('f0000000-0000-0000-0000-0000000000e4', 'T046_DP', 'يومي تغيير', 'خياط', 'active', date '2020-03-01'),
  ('f0000000-0000-0000-0000-0000000000e5', 'T046_PP', 'قطعة ثابت', 'خياط', 'active', date '2020-03-01');

insert into public.employee_pay_terms (employee_id, pay_basis, monthly_salary, effective_from)
values
  ('f0000000-0000-0000-0000-0000000000e2', 'monthly', 3000, date '2020-03-01'),
  ('f0000000-0000-0000-0000-0000000000e2', 'monthly', 6000, date '2020-03-16');

insert into public.employee_pay_terms (employee_id, pay_basis, weekly_salary, effective_from)
values
  ('f0000000-0000-0000-0000-0000000000e3', 'weekly', 700, date '2020-03-01'),
  ('f0000000-0000-0000-0000-0000000000e3', 'weekly', 1400, date '2020-03-16');

insert into public.employee_pay_terms (employee_id, pay_basis, daily_wage, effective_from)
values
  ('f0000000-0000-0000-0000-0000000000e4', 'daily', 100, date '2020-03-01'),
  ('f0000000-0000-0000-0000-0000000000e4', 'daily', 200, date '2020-03-16');

insert into public.employee_pay_terms (employee_id, pay_basis, piece_rate, effective_from)
values ('f0000000-0000-0000-0000-0000000000e5', 'piece', 5, date '2020-03-01');

insert into public.employee_attendance (employee_id, work_date, days)
values
  ('f0000000-0000-0000-0000-0000000000e4', date '2020-03-10', 1),
  ('f0000000-0000-0000-0000-0000000000e4', date '2020-03-20', 1);

select is(
  public.fn_fixed_pay_accrued('f0000000-0000-0000-0000-0000000000e2',
    date '2020-03-01', date '2020-03-31'),
  4548.39::numeric(14,2),
  'تغيير الراتب الشهري في منتصف الشهر: 15 يومًا قديم + 16 يومًا جديد = 4548.39');

select is(
  (select due from public.fn_period_due('f0000000-0000-0000-0000-0000000000e2',
    date '2020-03-01', date '2020-03-31')),
  4548.39::numeric(14,2),
  'تشغيل الرواتب يرى نفس الاستحقاق النسبي');

select is(
  public.fn_fixed_pay_accrued('f0000000-0000-0000-0000-0000000000e3',
    date '2020-03-01', date '2020-03-31'),
  4700.00::numeric(14,2),
  'تغيير الأجر الأسبوعي في منتصف الشهر يُحتسب بالنسب (4700)');

select is(
  public.fn_fixed_pay_accrued('f0000000-0000-0000-0000-0000000000e4',
    date '2020-03-01', date '2020-03-31'),
  300.00::numeric(14,2),
  'الأجر اليومي: يوم قديم 100 + يوم جديد 200 = 300');

select is(
  public.fn_fixed_pay_accrued('f0000000-0000-0000-0000-0000000000e5',
    date '2020-03-01', date '2020-03-31'),
  0::numeric(14,2),
  'صنايعي القطعة لا يدخل في تجميع الأجر الثابت');

select * from finish();
rollback;
