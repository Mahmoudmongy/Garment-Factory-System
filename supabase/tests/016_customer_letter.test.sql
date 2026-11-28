-- حرف التشغيل هو أول جزء من كود الشنطة (حرف العميل + المقاس + المسلسل)،
-- فتكراره بين عميلين بيخلي «MM0001» تشير لأكتر من شنطة. اللي بنتأكد منه هنا:
--   1. الحرف الفاضي بيتختار تلقائي، ومش بيرجع حرف مستخدم؛
--   2. الحرف المكرر بيترفض بالكود اللي الشاشة بتعرف تترجمه (E_LETTER_TAKEN)؛
--   3. كود الشنطة بيبدأ بحرف العميل فعلاً.
begin;
select plan(8);

-- Sign in as the seeded admin: the RPCs below check customer.create / customer.edit.
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- fixtures
-- The demo seed may already hold letters, so the fixtures must not assume any
-- particular letter is free. They take the first two unused letters from the
-- same generator the RPC uses; the third stays free for the blank-letter tests.
-- A literal like 'M' breaks the moment a customer with that letter exists.
create temp table tst_letters on commit drop as
select l, row_number() over (order by length(l), l) as n
  from (
    select chr(g)::text as l from generate_series(65, 90) g
    union all
    select chr(g) || chr(h) from generate_series(65, 90) g, generate_series(65, 90) h
  ) cand
 where not exists (
   select 1 from public.customers c
    where upper(btrim(coalesce(c.op_letter, ''))) = cand.l)
 order by length(l), l
 limit 3;

insert into public.customers (id, code, name, op_letter)
select 'c6000000-0000-0000-0000-000000000001', 'TSTL_A', 'عميل له حرف', l
  from tst_letters where n = 1
on conflict (code) do nothing;
insert into public.customers (id, code, name, op_letter)
select 'c6000000-0000-0000-0000-000000000002', 'TSTL_B', 'عميل تاني', l
  from tst_letters where n = 2
on conflict (code) do nothing;

-- ------------------------------------------------------------------ create
select is(
  (select public.rpc_create_customer(jsonb_build_object('name', 'عميل من غير حرف')) ->> 'op_letter'),
  (select l from tst_letters where n = 3),
  'a blank letter gets the first free letter');

select isnt(
  (select public.rpc_create_customer(jsonb_build_object('name', 'عميل تالت')) ->> 'op_letter'),
  (select l from tst_letters where n = 3),
  'the next blank letter does not repeat the one just taken');

select throws_ok(
  format($q$ select public.rpc_create_customer(jsonb_build_object(
    'name', 'عميل مكرر', 'op_letter', %L)) $q$,
    (select l from tst_letters where n = 1)),
  'P0001', null,
  'a letter already in use is refused');

-- Asserted by property, not by a literal: the seed may already hold letters, so
-- "the first free letter" is whatever is still unused.
select ok(
  (select not exists (
     select 1 from public.customers c
      where upper(btrim(coalesce(c.op_letter, ''))) = public.fn_customer_free_letter())
   and public.fn_customer_free_letter() ~ '^[A-Z]{1,2}$'),
  'the free-letter picker returns a letter no customer uses');

-- ------------------------------------------------------------------ update
select throws_ok(
  format($q$ select public.rpc_update_customer(
    'c6000000-0000-0000-0000-000000000002', jsonb_build_object('op_letter', %L)) $q$,
    (select l from tst_letters where n = 1)),
  'P0001', null,
  'moving another customer onto a used letter is refused');

select lives_ok(
  format($q$ select public.rpc_update_customer(
    'c6000000-0000-0000-0000-000000000002',
    jsonb_build_object('op_letter', %L)) $q$,
    (select l from tst_letters where n = 2)),
  'a customer keeping its own letter is accepted');

-- --------------------------------------------------------------- bundle code
insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, status)
values
  ('d6000000-0000-0000-0000-000000000001', 'TSTL_PO',
   'c6000000-0000-0000-0000-000000000001', 'قميص', 200, 40, 'open')
on conflict (code) do nothing;

-- The generated code must open with the customer's letter, so the label on the
-- bundle says whose work it is. The letter comes from the order's customer, not
-- from the argument — the second parameter is the size.
select ok(
  public.fn_bundle_code('d6000000-0000-0000-0000-000000000001', 'M')
    like (select l from tst_letters where n = 1) || 'M%',
  'the bundle code opens with the customer letter then the size');

-- The letter goes into a Code128 barcode on the label, and the encoder drops
-- anything outside ASCII without saying so — an Arabic letter would print as a
-- shorter code that no scanner can match to the bundle.
select throws_ok(
  format($q$ select public.rpc_create_customer(jsonb_build_object(
    'name', 'عميل بحرف عربي', 'op_letter', 'م')) $q$),
  'P0001', 'حرف التشغيل لازم يكون حرف إنجليزي%',
  'an Arabic letter is refused because the barcode cannot carry it');

select * from finish();
rollback;
