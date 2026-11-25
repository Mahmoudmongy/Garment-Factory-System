-- دمج وتقسيم الشنط: الشنطة هي وحدة الشغل اللي بتتطبع عليها الليبلات،
-- فأي عملية عليها لازم تحافظ على 3 حاجات:
--   1. مجموع القطع ما يتغيّرش — الدمج والتقسيم بيعيدوا التوزيع مش بيخلقوا شغل؛
--   2. الشنطة اللي عليها شغل مسلَّم ما تتلمسش — نقل مرحلة بين شنطتين معناه
--      نقل أجر صنايعي من غير ما حد ياخد باله؛
--   3. الكود التشغيلي يفضل فريد — الليبل المطبوع على الشنطة لازم يفضل يلاقيها.
begin;
select plan(15);

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name, op_letter)
values ('c5000000-0000-0000-0000-000000000001', 'TSTM_CUST', 'عميل دمج', 'B')
on conflict (code) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, status)
values
  ('d5000000-0000-0000-0000-000000000001', 'TSTM_PO',
   'c5000000-0000-0000-0000-000000000001', 'قميص', 200, 40, 'open')
on conflict (code) do nothing;

insert into public.production_order_stages (order_id, seq, stage_code, name_ar, rate)
values ('d5000000-0000-0000-0000-000000000001', 1, 'collar', 'تركيب الكول', 5)
on conflict do nothing;

-- Three bundles at M/اسود that may merge, one at L that must not join them,
-- and one at M that already has work and so must be refused.
insert into public.bundles (id, order_id, op_code, quantity, color, size, status)
values
  ('b5000000-0000-0000-0000-000000000001', 'd5000000-0000-0000-0000-000000000001',
   'TSTM_A', 10, 'اسود', 'M', 'open'),
  ('b5000000-0000-0000-0000-000000000002', 'd5000000-0000-0000-0000-000000000001',
   'TSTM_B', 15, 'اسود', 'M', 'open'),
  ('b5000000-0000-0000-0000-000000000003', 'd5000000-0000-0000-0000-000000000001',
   'TSTM_C', 20, 'اسود', 'L', 'open'),
  ('b5000000-0000-0000-0000-000000000004', 'd5000000-0000-0000-0000-000000000001',
   'TSTM_D', 5, 'اسود', 'M', 'in_progress')
on conflict (op_code) do nothing;

insert into public.employees (id, code, full_name, craft_stages, status)
values ('e5000000-0000-0000-0000-000000000001', 'TSTM_EMP', 'صنايعي دمج', '{collar}', 'active')
on conflict (code) do nothing;

insert into public.work_assignments (id, bundle_id, stage_code, employee_id, quantity, rate, status)
values ('f5000000-0000-0000-0000-000000000001',
        'b5000000-0000-0000-0000-000000000004', 'collar',
        'e5000000-0000-0000-0000-000000000001', 5, 5, 'open')
on conflict do nothing;

-- The RPCs check production.cutting.execute, so sign in as an admin profile.
insert into auth.users (id, email)
values ('55555555-5555-5555-5555-555555555555', 'tst_merge@local')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name)
values ('55555555-5555-5555-5555-555555555555', 'tst_merge', 'مدير دمج')
on conflict (id) do nothing;

delete from public.user_roles where profile_id = '55555555-5555-5555-5555-555555555555';
insert into public.user_roles (profile_id, role_id)
select '55555555-5555-5555-5555-555555555555', r.id
  from public.roles r where r.code = 'super_admin'
on conflict do nothing;

set local request.jwt.claims = '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}';

-- --------------------------------------------------------------- 1. الدمج
select is(
  (public.rpc_merge_bundles(
    array['b5000000-0000-0000-0000-000000000001',
          'b5000000-0000-0000-0000-000000000002']::uuid[]))->>'quantity',
  '25', 'merging 10 and 15 pieces leaves one bundle of 25');

select is(
  (select quantity from public.bundles where id = 'b5000000-0000-0000-0000-000000000001'),
  25, 'the surviving bundle carries the combined quantity');

select is(
  (select op_code from public.bundles where id = 'b5000000-0000-0000-0000-000000000001'),
  'TSTM_A', 'the earliest bundle keeps its code, so its printed label still resolves');

select is(
  (select status from public.bundles where id = 'b5000000-0000-0000-0000-000000000002'),
  'cancelled', 'the absorbed bundle is retired, not deleted');

select is(
  (select count(*)::integer from public.bundles
    where order_id = 'd5000000-0000-0000-0000-000000000001' and status <> 'cancelled'),
  3, 'the order still reports three live bundles');

-- ------------------------------------------------- 2. الدمج المرفوض
select throws_ok(
  $$select public.rpc_merge_bundles(
      array['b5000000-0000-0000-0000-000000000001',
            'b5000000-0000-0000-0000-000000000003']::uuid[])$$,
  null, null, 'a different size cannot be merged into the same bundle');

select throws_ok(
  $$select public.rpc_merge_bundles(
      array['b5000000-0000-0000-0000-000000000001',
            'b5000000-0000-0000-0000-000000000004']::uuid[])$$,
  null, null, 'a bundle with assigned work is refused');

select throws_ok(
  $$select public.rpc_merge_bundles(
      array['b5000000-0000-0000-0000-000000000001']::uuid[])$$,
  null, null, 'merging needs at least two bundles');

select is(
  (select quantity from public.bundles where id = 'b5000000-0000-0000-0000-000000000001'),
  25, 'every refused merge left the bundle untouched');

-- ------------------------------------------------------------- 3. التقسيم
select is(
  (public.rpc_split_bundle('b5000000-0000-0000-0000-000000000001', 5))->>'quantity',
  '5', 'splitting takes five pieces into a new bundle');

select is(
  (select quantity from public.bundles where id = 'b5000000-0000-0000-0000-000000000001'),
  20, 'the source bundle keeps the rest');

-- The new half is renumbered by the same scheme as its source:
-- <customer letter><size><serial> — here B (the customer's letter) + M + 4 digits.
select is(
  (select count(*)::integer from public.bundles
    where order_id = 'd5000000-0000-0000-0000-000000000001'
      and status <> 'cancelled' and op_code ~ '^BM[0-9]{4}$'),
  1, 'the split half gets a fresh code from the same scheme');

select is(
  (select size from public.bundles where id = 'b5000000-0000-0000-0000-000000000001'),
  'M', 'the source bundle keeps its size after the split');

select throws_ok(
  $$select public.rpc_split_bundle('b5000000-0000-0000-0000-000000000001', 20)$$,
  null, null, 'splitting the whole bundle is refused — it would leave an empty one');

select throws_ok(
  $$select public.rpc_split_bundle('b5000000-0000-0000-0000-000000000004', 2)$$,
  null, null, 'a bundle with assigned work cannot be split');

select * from finish();
rollback;
