-- Bundle split: quantity bookkeeping, code movement, and the guards that keep a
-- split from stranding work that is already out with a worker.
begin;
select plan(17);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (public.rpc_create_customer('محمود الجندي', '01011550189', 'M') ->> 'operating_letter'),
  'M', 'customer for the split run');

select is(
  (public.rpc_create_production_order(
     (select id from public.customers where operating_letter = 'M'),
     'جاكيت تومي', 240, 130,
     'aaaaaaaa-0000-0000-0000-000000000001',
     current_date + 10, null) ->> 'code'),
  'PO0001', 'order for the split run');

select is(
  (public.rpc_execute_cutting(
     (select id from public.production_orders where code = 'PO0001'),
     '[{"colour":"إسود","size":"M","quantity":80}]'::jsonb, 40) ->> 'bundles')::int,
  2, '80 pieces at 40/bundle makes 2 bundles');

create temp table _b as
  select id, code, quantity from public.bundles
   where order_id = (select id from public.production_orders where code = 'PO0001')
   order by code limit 1;

select is((select quantity from _b), 40::numeric, 'bundle starts at 40 pieces');

-- ---------------------------------------------------------------- happy path
select is(
  (public.rpc_split_bundle((select id from _b), 15) ->> 'quantity')::numeric,
  15::numeric, 'split off 15 pieces');

select is(
  (select quantity from public.bundles where id = (select id from _b)),
  25::numeric, 'the original bundle keeps the remainder');

select is(
  (select count(*) from public.bundles
    where order_id = (select id from public.production_orders where code = 'PO0001'))::int,
  3, 'a third bundle now exists');

select is(
  (select count(*) from public.operational_codes
    where bundle_id = (select id from _b))::int,
  25, 'the original bundle keeps 25 operational codes');

select is(
  (select count(*) from public.operational_codes oc
     join public.bundles b on b.id = oc.bundle_id
    where b.order_id = (select id from public.production_orders where code = 'PO0001')
      and b.quantity = 15)::int,
  15, 'the new bundle got exactly 15 operational codes');

select is(
  (select sum(quantity) from public.bundles
    where order_id = (select id from public.production_orders where code = 'PO0001')),
  80::numeric, 'split conserves the total piece count');

select is(
  (select count(distinct code) from public.operational_codes), 80::bigint,
  'no operational code was duplicated or lost');

-- ---------------------------------------------------------------- guards
select throws_ok(
  format($$ select public.rpc_split_bundle(%L::uuid, 25) $$, (select id from _b)),
  'P0001', 'E_SPLIT_QUANTITY — 25',
  'cannot split off the whole bundle');

select throws_ok(
  format($$ select public.rpc_split_bundle(%L::uuid, 0) $$, (select id from _b)),
  'P0001', 'E_SPLIT_QUANTITY — 25', 'cannot split off zero pieces');

select throws_ok(
  format($$ select public.rpc_split_bundle(%L::uuid, 2.5) $$, (select id from _b)),
  'P0001', 'E_WHOLE_PIECES', 'splitting must be in whole pieces');

-- ---------------------------------------------------------------- in-flight guard
select is(
  (public.rpc_create_employee('محمد محمود', 'worker', 'تعريش', '01011550189') ->> 'code'),
  'W0001', 'worker for the assignment');

select is(
  (public.rpc_assign_bundle(
     (select id from _b), 'collar',
     (select id from public.employees where name = 'محمد محمود')) ->> 'piece_rate')::numeric,
  0::numeric, 'bundle handed to a worker');

select throws_ok(
  format($$ select public.rpc_split_bundle(%L::uuid, 5) $$, (select id from _b)),
  'P0001', 'E_BUNDLE_IN_FLIGHT',
  'a bundle out with a worker cannot be split');

select * from finish();
rollback;
