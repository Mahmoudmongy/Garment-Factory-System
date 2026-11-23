-- إضافة بند مصروف جديد من الشاشة.
--
-- الشاشة بتبعت { p_name } بس. الدالة كانت بتطلب p_overhead إجباري، فـPostgREST
-- كان بيرمي "function ... does not exist" — والمستخدم كان بيشوف خطأ من غير
-- سبب مفهوم. الاختبار ده بينادي بنفس شكل الواجهة بالظبط، مش بالشكل «الصح»،
-- عشان لو التوقيع اتغيّر تاني يتكسر هنا قبل ما يوصل للمصنع.
begin;
select plan(8);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

delete from public.expense_categories where name_ar like 'بند اختبار 008%';
delete from public.rpc_idempotency where key like 'cat-test-008%';

-- (1) النداء اللي الواجهة بتعمله فعلاً: p_name لوحده. ده اللي كان بيرمي.
select lives_ok(
  $$ select public.rpc_add_expense_category('بند اختبار 008') $$,
  'a category can be added with the name alone, exactly as the screen sends it');

-- (2) الاسم رجع صح
select is(
  (select name_ar from public.expense_categories where name_ar = 'بند اختبار 008'),
  'بند اختبار 008',
  'the category is stored under the name that was typed');

-- (3) ليه كود
select ok(
  (select coalesce(code, '') <> '' from public.expense_categories where name_ar = 'بند اختبار 008'),
  'the new category got a code');

-- (4) is_overhead افتراضياً true — وإلا مش هيتوزّع على الأوامر
select ok(
  (select is_overhead from public.expense_categories where name_ar = 'بند اختبار 008'),
  'a new category is overhead by default, so it is spread over the orders');

-- (5) p_overhead الصريح لسه شغال
select lives_ok(
  $$ select public.rpc_add_expense_category('بند اختبار 008 مش عام', false) $$,
  'p_overhead can still be passed explicitly');

select ok(
  (select not is_overhead from public.expense_categories where name_ar = 'بند اختبار 008 مش عام'),
  'an explicit p_overhead = false is respected');

-- (6) التكرار لسه متمسك — الإصلاح مش فتح باب
select throws_ok(
  $$ select public.rpc_add_expense_category('بند اختبار 008') $$,
  'P0001', 'this category already exists',
  'the same name is still refused as a duplicate');

-- (7) الاسم الفاضي لسه متمسك
select throws_ok(
  $$ select public.rpc_add_expense_category('   ') $$,
  'P0001', 'category name is required',
  'a blank name is still refused');

select * from finish();
rollback;
