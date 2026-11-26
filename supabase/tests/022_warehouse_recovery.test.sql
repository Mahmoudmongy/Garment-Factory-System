-- Required warehouse recovery and fail-fast contract.
begin;
select plan(6);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select ok(exists (
  select 1 from public.warehouses where kind = 'customer_fabric' and is_active
), 'the customer fabric warehouse is available');

select ok(exists (
  select 1 from public.warehouses where kind = 'factory_consumables' and is_active
), 'the factory consumables warehouse is available');

select ok(exists (
  select 1 from public.warehouses where kind = 'finished_goods' and is_active
), 'the finished goods warehouse is available');

select ok(public.fn_warehouse_for('customer_fabric') is not null,
  'the customer fabric receipt resolves a real warehouse');

-- An intentionally disabled warehouse must produce a stable domain error,
-- not a NOT NULL violation in inventory_transactions.
update public.warehouses
   set is_active = false
 where kind = 'customer_fabric';

select throws_ok(
  $$ select public.fn_warehouse_for('customer_fabric') $$,
  'P0001',
  'required warehouse is not configured: customer_fabric',
  'a missing active warehouse is reported explicitly');

update public.warehouses
   set is_active = true
 where kind = 'customer_fabric';

select ok(public.fn_warehouse_for('customer_fabric') is not null,
  'the receipt path works again after the warehouse is restored');

select * from finish();
rollback;
