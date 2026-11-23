-- سجل الأخطاء اليومي.
--
-- القاعدة اللي بيحميها الملف: نفس الخطأ اللي بيحصل ٢٠٠ مرة في اليوم لازم
-- يبقى صف واحد بعدّاد، وإلا السجل بيغرق والمصنع مش هيراجعه. والصلاحية:
-- أي مستخدم داخل يسجّل، والقراءة بس لصاحب audit.view.
begin;
select plan(9);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

delete from public.app_errors where code like 'E_TEST008%';

-- (1) التسجيل شغال
select ok(
  (public.rpc_log_app_error('E_TEST008', 'expenses', 'rpc_add_expense_category', 'خطأ تجريبي')
     ->>'logged')::boolean,
  'an error can be logged from the browser');

-- (2) نفس الخطأ تاني — صف واحد بس
select public.rpc_log_app_error('E_TEST008', 'expenses', 'rpc_add_expense_category', 'خطأ تجريبي');
select public.rpc_log_app_error('E_TEST008', 'expenses', 'rpc_add_expense_category', 'خطأ تجريبي');

select is(
  (select count(*)::int from public.app_errors where code = 'E_TEST008'),
  1,
  'the same error three times is one row, not three');

select is(
  (select occurrences from public.app_errors where code = 'E_TEST008'),
  3,
  'the repeat is counted in occurrences');

-- (3) شاشة تانية = صف منفصل، عشان نعرف الخطأ بيحصل فين
select public.rpc_log_app_error('E_TEST008', 'customers', 'rpc_add_expense_category', 'خطأ تجريبي');
select is(
  (select count(*)::int from public.app_errors where code = 'E_TEST008'),
  2,
  'the same error on another screen is a separate row');

-- (4) بعد ما يتعلّم إنه اتصلح، اللي بعده بيفتح صف جديد
--     (مش بيزوّد عدّاد صف مقفول — وإلا الخطأ اللي رجع مش هيبان)
select public.rpc_resolve_app_error(
  (select id from public.app_errors
    where code = 'E_TEST008' and screen = 'expenses'));

select public.rpc_log_app_error('E_TEST008', 'expenses', 'rpc_add_expense_category', 'رجع تاني');

select is(
  (select count(*)::int from public.app_errors
    where code = 'E_TEST008' and screen = 'expenses'),
  2,
  'an error that comes back after being resolved opens a new row');

select is(
  (select occurrences from public.app_errors
    where code = 'E_TEST008' and screen = 'expenses' and resolved_at is null),
  1,
  'the new row starts its own count at one');

-- (5) الكود الفاضي بيتخزّن كـE_UNKNOWN بدل ما يبوّظ الصف
select public.rpc_log_app_error('', null, null, null);
select ok(
  exists (select 1 from public.app_errors where code = 'E_UNKNOWN'),
  'a blank code is stored as E_UNKNOWN');

-- (6) القراءة محتاجة audit.view: حد من غير الصلاحية مش بيشوف حاجة.
--     لازم set role: psql كـpostgres بيتخطى RLS، فالاختبار من غير كده بيعدّي
--     كذبة — بيدّي ٥ صفوف وانت فاكر إن الصلاحية شغالة.
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::int from public.app_errors),
  0,
  'a user without audit.view sees no error rows');

-- (7) ومش قادر يعلّم حاجة إنها اتصلحت
select throws_ok(
  $$ select public.rpc_resolve_app_error(
       (select id from public.app_errors where code = 'E_TEST008' limit 1)) $$,
  'P0001', null,
  'a user without audit.view cannot resolve an error');

select * from finish();
rollback;
