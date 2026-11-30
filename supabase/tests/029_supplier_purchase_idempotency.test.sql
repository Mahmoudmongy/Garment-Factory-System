-- Supplier purchase idempotency must include supplier and paid-now terms.
begin;
select plan(7);
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.suppliers(id,code,name)
values
 ('e1000000-0000-0000-0000-000000000001','SUP-IDEM-A','Idempotency supplier A'),
 ('e1000000-0000-0000-0000-000000000002','SUP-IDEM-B','Idempotency supplier B')
on conflict (id) do nothing;

insert into public.items(id,code,name,category,base_unit,default_cost)
values ('e2000000-0000-0000-0000-000000000001','ITM-IDEM-1','Idempotency test item','other','قطعة',10)
on conflict (id) do nothing;

select lives_ok(
  $$ select public.rpc_purchase_supplies(
    p_account => (select id from public.financial_accounts order by code limit 1),
    p_date => current_date,
    p_lines => '[{"item_id":"e2000000-0000-0000-0000-000000000001","quantity":2,"unit_cost":10}]'::jsonb,
    p_shipping => 0,
    p_shipping_description => null,
    p_order => null,
    p_supplier => 'Idempotency supplier',
    p_notes => 'supplier idempotency regression',
    p_payment => '{}'::jsonb,
    p_key => 'supplier-idempotency-regression',
    p_supplier_id => 'e1000000-0000-0000-0000-000000000001',
    p_paid_now => 0
  ) $$,
  'the first credit purchase is created');

select is(
  (select count(*)::text from public.purchases where idempotency_key='supplier-idempotency-regression'),
  '1',
  'the first request creates one purchase');

select lives_ok(
  $$ select public.rpc_purchase_supplies(
    p_account => (select id from public.financial_accounts order by code limit 1),
    p_date => current_date,
    p_lines => '[{"item_id":"e2000000-0000-0000-0000-000000000001","quantity":2,"unit_cost":10}]'::jsonb,
    p_shipping => 0,
    p_shipping_description => null,
    p_order => null,
    p_supplier => 'Idempotency supplier',
    p_notes => 'supplier idempotency regression',
    p_payment => '{}'::jsonb,
    p_key => 'supplier-idempotency-regression',
    p_supplier_id => 'e1000000-0000-0000-0000-000000000001',
    p_paid_now => 0
  ) $$,
  'replaying the identical payload returns the original purchase');

select is(
  (select count(*)::text from public.inventory_transactions
    where source_type='purchase'
      and source_id=(select id from public.purchases where idempotency_key='supplier-idempotency-regression')),
  '1',
  'an identical replay does not duplicate the stock receipt');

select throws_ok(
  $$ select public.rpc_purchase_supplies(
    p_account => (select id from public.financial_accounts order by code limit 1),
    p_date => current_date,
    p_lines => '[{"item_id":"e2000000-0000-0000-0000-000000000001","quantity":2,"unit_cost":10}]'::jsonb,
    p_shipping => 0,
    p_shipping_description => null,
    p_order => null,
    p_supplier => 'Idempotency supplier',
    p_notes => 'supplier idempotency regression',
    p_payment => '{}'::jsonb,
    p_key => 'supplier-idempotency-regression',
    p_supplier_id => 'e1000000-0000-0000-0000-000000000002',
    p_paid_now => 0
  ) $$,
  'P0001', null,
  'reusing the key with a different supplier is rejected');

select throws_ok(
  $$ select public.rpc_purchase_supplies(
    p_account => (select id from public.financial_accounts order by code limit 1),
    p_date => current_date,
    p_lines => '[{"item_id":"e2000000-0000-0000-0000-000000000001","quantity":2,"unit_cost":10}]'::jsonb,
    p_shipping => 0,
    p_shipping_description => null,
    p_order => null,
    p_supplier => 'Idempotency supplier',
    p_notes => 'supplier idempotency regression',
    p_payment => '{}'::jsonb,
    p_key => 'supplier-idempotency-regression',
    p_supplier_id => 'e1000000-0000-0000-0000-000000000001',
    p_paid_now => 5
  ) $$,
  'P0001', null,
  'reusing the key with a different paid-now amount is rejected');

select is(
  (select count(*)::text from public.purchases where idempotency_key='supplier-idempotency-regression'),
  '1',
  'conflicting replays do not create additional purchases');

select * from finish();
rollback;
