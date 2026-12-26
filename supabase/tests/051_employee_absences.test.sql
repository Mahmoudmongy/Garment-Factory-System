-- 0121 — غياب الأجور الثابتة: الخصم من الشهر/الأسبوع، وسلامة الحضور.
begin;
select plan(13);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.employees (id, code, full_name, job_title, status, start_date)
values
  ('a1210000-0000-0000-0000-0000000000e1', 'T051_M', 'شهري غياب', 'مشرف', 'active', date '2020-03-01'),
  ('a1210000-0000-0000-0000-0000000000e2', 'T051_W', 'أسبوعي غياب', 'مشرف', 'active', date '2020-03-01'),
  ('a1210000-0000-0000-0000-0000000000e3', 'T051_D', 'يومي حضور', 'عامل', 'active', date '2020-03-01'),
  ('a1210000-0000-0000-0000-0000000000e4', 'T051_P', 'بالقطعة', 'خياط', 'active', date '2020-03-01');

insert into public.employee_pay_terms
  (employee_id, pay_basis, monthly_salary, weekly_salary, daily_wage, piece_rate, effective_from)
values
  ('a1210000-0000-0000-0000-0000000000e1', 'monthly', 3000, 0, 0, 0, date '2020-03-01'),
  ('a1210000-0000-0000-0000-0000000000e2', 'weekly', 0, 700, 0, 0, date '2020-03-01'),
  ('a1210000-0000-0000-0000-0000000000e3', 'daily', 0, 0, 100, 0, date '2020-03-01'),
  ('a1210000-0000-0000-0000-0000000000e4', 'piece', 0, 0, 0, 5, date '2020-03-01');

insert into public.employee_absences (employee_id, absence_date, days)
values
  ('a1210000-0000-0000-0000-0000000000e1', date '2020-03-10', 1),
  ('a1210000-0000-0000-0000-0000000000e1', date '2020-03-15', 0.5),
  ('a1210000-0000-0000-0000-0000000000e2', date '2020-03-04', 1);

insert into public.employee_attendance (employee_id, work_date, days)
values
  ('a1210000-0000-0000-0000-0000000000e3', date '2020-03-02', 1),
  ('a1210000-0000-0000-0000-0000000000e3', date '2020-03-03', 1);

select is(
  public.fn_absence_days('a1210000-0000-0000-0000-0000000000e1',
    date '2020-03-01', date '2020-04-01'),
  1.50::numeric(14,2),
  'أيام الغياب داخل الشهر = 1.5');

select is(
  public.fn_fixed_pay_accrued('a1210000-0000-0000-0000-0000000000e1',
    date '2020-03-01', date '2020-03-31'),
  2854.84::numeric(14,2),
  'الشهري: 3000 ناقص غياب 1.5 يوم من 31 = 2854.84');

select is(
  public.fn_fixed_pay_accrued('a1210000-0000-0000-0000-0000000000e2',
    date '2020-03-01', date '2020-03-07'),
  600.00::numeric(14,2),
  'الأسبوعي: 700 عن 7 أيام ناقص غياب يوم = 600');

select is(
  public.fn_fixed_pay_accrued('a1210000-0000-0000-0000-0000000000e3',
    date '2020-03-01', date '2020-03-31'),
  200.00::numeric(14,2),
  'اليومي: يومان حضور × 100 = 200');

select is(
  (public.rpc_mark_absence('a1210000-0000-0000-0000-0000000000e1',
    date '2020-03-20', 1, 'اختبار') ->> 'days')::numeric,
  1.00::numeric(4,2),
  'rpc_mark_absence يسجل يوم غياب');

select is(
  (select count(*) from public.employee_absences
    where employee_id = 'a1210000-0000-0000-0000-0000000000e1'
      and absence_date = date '2020-03-20'),
  1::bigint,
  'الغياب المسجل موجود مرة واحدة');

select is(
  (public.rpc_mark_attendance('a1210000-0000-0000-0000-0000000000e1',
    date '2020-03-20', 1) ->> 'days')::numeric,
  1.00::numeric(4,2),
  'rpc_mark_attendance يسجل الحضور');

select is(
  (select count(*) from public.employee_absences
    where employee_id = 'a1210000-0000-0000-0000-0000000000e1'
      and absence_date = date '2020-03-20'),
  0::bigint,
  'تسجيل الحضور يمسح غياب نفس اليوم');

select is(
  (public.rpc_delete_absence('a1210000-0000-0000-0000-0000000000e2',
    date '2020-03-04') ->> 'deleted')::boolean,
  true,
  'حذف الغياب يرجع deleted=true');

select is(
  (public.rpc_delete_absence('a1210000-0000-0000-0000-0000000000e2',
    date '2020-03-04') ->> 'deleted')::boolean,
  false,
  'حذف غياب غير موجود يرجع deleted=false');

select throws_ok(
  $$select public.rpc_mark_absence(
      'a1210000-0000-0000-0000-0000000000e4', date '2020-03-10', 1, null)$$,
  'P0001', null,
  'صنايعي القطعة لا يقبل تسجيل غياب');

select throws_ok(
  $$select public.rpc_mark_absence(
      'a1210000-0000-0000-0000-0000000000e1', date '2999-01-01', 1, null)$$,
  'P0001', null,
  'لا يمكن تسجيل غياب في المستقبل');

select is(
  (select count(*) from public.employee_absences
    where employee_id = 'a1210000-0000-0000-0000-0000000000e1'),
  2::bigint,
  'لا تتغير أيام الغياب الأصلية بعد اختبارات الحضور');

select * from finish();
rollback;
