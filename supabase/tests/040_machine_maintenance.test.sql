-- 0093 — سجل صيانة الماكينات.
--
-- اللي بيحميه الاختبار: التكلفة بتطلع من حساب حقيقي وبتتحرك مرة واحدة بس.
-- الشاشة بتعرض «تكلفة الصيانة» على كارت الماكينة، والتقارير المالية بتعرض
-- الصرف على الحساب. لو المبلغ اتسجل على المستند بس من غير حركة مالية،
-- الرقمين هيفضلوا مختلفين ومحدش هيعرف ليه.
--
-- الاختبار بيمشي الحالة كاملة: صيانة بتكلفة → حركة صرف واحدة → إعادة نفس
-- النداء بنفس المفتاح ما بتصرفش تاني → صيانة بدون تكلفة ما بتعملش حركة →
-- تكلفة من غير حساب بتترفض قبل أي كتابة.

begin;
select plan(12);

insert into public.machines (id, code, name, kind, is_active)
values ('e9300000-0000-0000-0000-000000000aa1', 'TSTU_M1', 'ماكينة أوفر', 'overlock', true)
on conflict (code) do nothing;

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- 1. تسجيل صيانة
select is(
  (public.rpc_log_maintenance(
     'e9300000-0000-0000-0000-000000000aa1', 'تغيير إبرة وضبط الغرزة',
     150, current_date, 'إبرة أوفر',
     'bbbbbbbb-0000-0000-0000-000000000001', 'maint-key-1'
   ) ->> 'cost')::numeric(14,2),
  150.00::numeric(14,2), 'الصيانة اتسجلت بتكلفتها');

-- 2. قطعة الغيار اتحفظت في عمودها
select is(
  (select part from public.machine_maintenance
    where machine_id = 'e9300000-0000-0000-0000-000000000aa1'
      and description = 'تغيير إبرة وضبط الغرزة'),
  'إبرة أوفر', 'قطعة الغيار اتحفظت لوحدها مش جوه الوصف');

-- 3. التكلفة بقت مصروف حقيقي في تصنيف الصيانة
select is(
  (select count(*)::int from public.expenses
    where machine_id = 'e9300000-0000-0000-0000-000000000aa1'),
  1, 'مصروف واحد اتسجل على الماكينة');

select is(
  (select e.amount
     from public.expenses e
     join public.expense_categories c on c.id = e.category_id
    where e.machine_id = 'e9300000-0000-0000-0000-000000000aa1'),
  150.00::numeric(14,2), 'المصروف في تصنيف الصيانة بمبلغ التكلفة');

-- 4. الصرف اتعمل مرة واحدة بس، ومربوط بالمصروف
select is(
  (select count(*)::int from public.financial_transactions
    where source_type = 'expense'),
  1, 'حركة صرف واحدة اتسجلت');

-- 5. الرصيد نقص فعلًا
select is(
  (select current_balance from public.v_account_balances
    where account_id = 'bbbbbbbb-0000-0000-0000-000000000001'),
  49850.00::numeric(14,2), 'رصيد الخزنة نقص بمقدار التكلفة');

-- ---------------------------------------------------------------- 6. إعادة النداء بنفس المفتاح
select is(
  (public.rpc_log_maintenance(
     'e9300000-0000-0000-0000-000000000aa1', 'تغيير إبرة وضبط الغرزة',
     150, current_date, 'إبرة أوفر',
     'bbbbbbbb-0000-0000-0000-000000000001', 'maint-key-1'
   ) ->> 'id'),
  (select id::text from public.machine_maintenance
    where machine_id = 'e9300000-0000-0000-0000-000000000aa1'
      and description = 'تغيير إبرة وضبط الغرزة'),
  'إعادة نفس المفتاح بترجع نفس المستند مش مستند جديد');

select is(
  (select count(*)::int from public.financial_transactions
    where source_type = 'expense'),
  1, 'إعادة النداء ما صرفتش تاني');

select is(
  (select count(*)::int from public.expenses
    where machine_id = 'e9300000-0000-0000-0000-000000000aa1'),
  1, 'إعادة النداء ما عملتش مصروف تاني');

-- ---------------------------------------------------------------- 7. صيانة بلا تكلفة
select lives_ok(
  $$ select public.rpc_log_maintenance(
       'e9300000-0000-0000-0000-000000000aa1', 'تنظيف وتزييت', 0,
       current_date, null, null, 'maint-key-2') $$,
  'صيانة بلا تكلفة بتتسجل من غير حساب');

select is(
  (select count(*)::int from public.financial_transactions
    where source_type = 'expense'),
  1, 'الصيانة بلا تكلفة ما عملتش حركة صرف');

-- ---------------------------------------------------------------- 8. تكلفة من غير حساب
select throws_ok(
  $$ select public.rpc_log_maintenance(
       'e9300000-0000-0000-0000-000000000aa1', 'صيانة بلا حساب', 200,
       current_date, null, null, 'maint-key-3') $$,
  'P0001', null,
  'تكلفة من غير حساب بتترفض — مفيش مبلغ معلّق في الهوا');

select * from finish();
rollback;
