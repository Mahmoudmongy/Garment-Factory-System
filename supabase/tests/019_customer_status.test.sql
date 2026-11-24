-- «الحالة» في فورم العميل (نشط / موقوف) كانت بتتحفظ في الواجهة وبتتبعت في
-- الطلب، لكن مفيش RPC كان بيقرا is_active — فالعميل يفضل نشط والاختيار يضيع
-- من غير أي رسالة. اللي بنتأكد منه:
--   1. الإنشاء بيحترم is_active؛
--   2. التعديل بيوقّف العميل فعلًا؛
--   3. الطلب اللي مش بيبعت is_active ما بيغيّرش الحالة (الـpatch مش صف كامل).
begin;
select plan(5);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- create
select is(
  (select public.rpc_create_customer(
     jsonb_build_object('name', 'عميل موقوف', 'is_active', false)) ->> 'is_active'),
  'false',
  'creating a stopped customer stores is_active = false');

select is(
  (select public.rpc_create_customer(
     jsonb_build_object('name', 'عميل من غير حالة')) ->> 'is_active'),
  'true',
  'omitting is_active still creates an active customer');

-- ---------------------------------------------------------------- update
create temp table t_cust as
  select (public.rpc_create_customer(jsonb_build_object('name', 'عميل للاختبار'))) as row;

select is(
  (select public.rpc_update_customer(
     (select (row ->> 'id')::uuid from t_cust),
     jsonb_build_object('is_active', false)) ->> 'is_active'),
  'false',
  'stopping a customer through the edit path takes effect');

select ok(
  (select not is_active from public.customers
    where id = (select (row ->> 'id')::uuid from t_cust)),
  'the stored row is inactive, not just the response');

select is(
  (select public.rpc_update_customer(
     (select (row ->> 'id')::uuid from t_cust),
     jsonb_build_object('name', 'عميل للاختبار')) ->> 'is_active'),
  'false',
  'a patch that omits is_active leaves the status alone');

select * from finish();
rollback;
