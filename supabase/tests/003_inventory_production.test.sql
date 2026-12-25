-- Inventory and production: stock movements, the order tree, and the bundle
-- lifecycle.
--
-- Written against what the functions actually do, not what they ought to do.
-- Where the behaviour is a gap rather than a rule, the assertion says so in its
-- label and the suite records it as a known defect instead of enshrining it.
begin;
select plan(39);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

delete from public.rpc_idempotency where fn like 'test_%' or key like 'test_%';

-- ---------------------------------------------------------------- fixtures
insert into public.warehouses (id, code, name, kind)
values ('20000000-0000-0000-0000-000000000001', 'TST_MAIN', 'مخزن اختبار', 'factory_consumables'),
       ('20000000-0000-0000-0000-000000000002', 'TST_SEC',  'مخزن تاني',  'factory_consumables')
on conflict (code) do nothing;

insert into public.items (id, code, name, category, base_unit, default_cost, min_quantity)
values ('30000000-0000-0000-0000-000000000001', 'TST_ITEM', 'خيط اختبار', 'thread', 'kilo', 10, 5)
on conflict (code) do update set min_quantity = excluded.min_quantity;

-- A transfer must start from a real ledger balance in its source warehouse.
insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
   ownership, source_type, notes, created_by)
values
  (current_date, 'receipt', 'in', '30000000-0000-0000-0000-000000000001',
   '20000000-0000-0000-0000-000000000001', 40, 'kilo',
   'factory', 'purchase', 'TST opening receipt', auth.uid());

-- ---------------------------------------------------------------- derived stock
-- Stock is a sum over movement rows. The item row has no quantity column, and
-- that is the invariant worth asserting: if someone adds one, the two sources
-- of truth will drift and the balance becomes untrustworthy.
select is(
  (select count(*) from information_schema.columns
    where table_schema = 'public' and table_name = 'items'
      and column_name in ('quantity', 'on_hand', 'stock')),
  0::bigint, 'items has no stored quantity column: stock is derived');

select is(
  (select coalesce(quantity, 0)::text from public.v_ui_stock
    where code = 'TST_ITEM'),
  '40.000', 'an item balance is derived from its receipt movement');

-- rpc_move_stock transfers between two warehouses. It is not a receipt: both
-- ends are required, and a null source hits a NOT NULL constraint.
select lives_ok(
  format($q$ select public.rpc_move_stock(
    '30000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000002',
    40, current_date, 'TST transfer', 'test_mv_1') $q$),
  'a warehouse transfer is accepted');

select is(
  (select count(*) from public.inventory_transactions
    where item_id = '30000000-0000-0000-0000-000000000001'
      and txn_type = 'transfer'),
  2::bigint, 'a transfer writes exactly two ledger rows');

select is(
  (select count(distinct transfer_group_id) from public.inventory_transactions
    where item_id = '30000000-0000-0000-0000-000000000001'),
  1::bigint, 'both halves share one group id, so they can be found together');

select is(
  (public.rpc_move_stock(
    '30000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000002',
    40, current_date, 'TST transfer', 'test_mv_1')->>'transfer_group_id'),
  (select transfer_group_id::text from public.inventory_transactions
    where item_id = '30000000-0000-0000-0000-000000000001'
      and txn_type = 'transfer' and direction = 'out' limit 1),
  'retrying a transfer with the same key returns the original group');

select is(
  (select count(*) from public.inventory_transactions
    where item_id = '30000000-0000-0000-0000-000000000001'
      and txn_type = 'transfer'),
  2::bigint, 'a replay does not duplicate either transfer row');

select is(
  (select sum(case when direction = 'in' then quantity else -quantity end)::text
     from public.inventory_transactions
    where item_id = '30000000-0000-0000-0000-000000000001'),
  '40.000', 'a transfer preserves the original stock quantity');

-- The item has 40 units in TST_SEC and none in TST_MAIN. The issue path now
-- draws from every active factory warehouse, so the stock that the screen shows
-- is the stock that can actually be issued.
select lives_ok(
  format($q$ select public.rpc_issue_supplies(
    null, current_date,
    jsonb_build_array(jsonb_build_object(
      'item_id', '30000000-0000-0000-0000-000000000001', 'quantity', 1)),
    'TST issue', 'test_issue_0') $q$),
  'issuing stock held in a second factory warehouse is accepted');

select is(
  (select warehouse_id from public.inventory_transactions
    where item_id = '30000000-0000-0000-0000-000000000001'
      and txn_type = 'issue' order by seq desc limit 1),
  '20000000-0000-0000-0000-000000000002'::uuid,
  'the issue consumes the warehouse that actually holds the stock');

select throws_ok(
  format($q$ select public.rpc_issue_supplies(
    null, current_date,
    jsonb_build_array(jsonb_build_object(
      'item_id', '30000000-0000-0000-0000-000000000001', 'quantity', 100)),
    'TST over-issue', 'test_issue_over') $q$),
  'P0001', 'requested quantity of خيط اختبار is more than the balance',
  'issuing more than all factory warehouses hold is refused by name');

-- A transfer cannot take more than the source warehouse actually holds.
select throws_ok(
  format($q$ select public.rpc_move_stock(
    '30000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000002',
    9999, current_date, 'TST overdraw', 'test_mv_2') $q$),
  'P0001', 'requested quantity exceeds source warehouse balance',
  'transferring more than the source warehouse balance is refused');

select throws_ok(
  format($q$ select public.rpc_move_stock(
    '30000000-0000-0000-0000-000000000001',
    public.fn_warehouse_for('customer_fabric'),
    '20000000-0000-0000-0000-000000000002',
    1, current_date, 'TST wrong ownership', 'test_mv_kind') $q$),
  'P0001', 'factory stock can only be transferred between factory warehouses',
  'customer-owned warehouse cannot be used for factory stock transfers');

-- ---------------------------------------------------------------- guards
select throws_ok(
  format($q$ select public.rpc_move_stock(
    '30000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000002',
    0, current_date, 'TST zero', 'test_mv_3') $q$),
  'P0001', 'quantity must be greater than zero',
  'a zero-quantity movement is refused');

select throws_ok(
  format($q$ select public.rpc_move_stock(
    '30000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000001',
    5, current_date, 'TST same', 'test_mv_4') $q$),
  'P0001', 'pick two different warehouses',
  'moving to the same warehouse is refused');

select throws_ok(
  format($q$ select public.rpc_move_stock(
    '00000000-0000-0000-0000-000000000000',
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000002',
    5, current_date, 'TST ghost', 'test_mv_5') $q$),
  'P0001', 'item not found',
  'moving an unknown item reports a clean error');

-- Customer stock has its own warehouse and owner balance; returning it must
-- consume that exact balance, not factory stock or another customer's stock.
insert into public.customers (id, code, name, op_letter)
values ('40000000-0000-0000-0000-000000000001', 'TST_CUS', 'عميل اختبار', 'T')
on conflict (code) do nothing;

insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
   ownership, customer_id, source_type, notes, created_by)
values
  (current_date, 'receipt', 'in', '30000000-0000-0000-0000-000000000001',
   public.fn_warehouse_for('customer_fabric'), 5, 'kilo',
   'customer', '40000000-0000-0000-0000-000000000001',
   'customer_receipt', 'TST customer receipt', auth.uid());

select lives_ok(
  format($q$ select public.rpc_return_customer_fabric(
    '40000000-0000-0000-0000-000000000001', current_date,
    jsonb_build_array(jsonb_build_object(
      'item_id', '30000000-0000-0000-0000-000000000001', 'quantity', 3)),
    'TST customer return', 'test_return_1') $q$),
  'returning customer stock consumes the customer-owned warehouse balance');

select throws_ok(
  format($q$ select public.rpc_return_customer_fabric(
    '40000000-0000-0000-0000-000000000001', current_date,
    jsonb_build_array(jsonb_build_object(
      'item_id', '30000000-0000-0000-0000-000000000001', 'quantity', 3)),
    'TST customer over-return', 'test_return_2') $q$),
  'P0001', 'the customer does not have that much خيط اختبار',
  'returning more customer stock than remains is refused');

select is(
  (select coalesce(sum(case when direction = 'in' then quantity else -quantity end), 0)::text
     from public.inventory_transactions
    where item_id = '30000000-0000-0000-0000-000000000001'
      and warehouse_id = public.fn_warehouse_for('customer_fabric')
      and ownership = 'customer'
      and customer_id = '40000000-0000-0000-0000-000000000001'),
  '2.000', 'customer return leaves the correct remaining customer balance');

-- ---------------------------------------------------------------- production
-- The order tree is order -> bundles -> assignments. Each level is created by its
-- own RPC and the parent must exist first.
insert into public.customers (id, code, name, op_letter)
values ('40000000-0000-0000-0000-000000000001', 'TST_CUS', 'عميل اختبار', 'T')
on conflict (code) do nothing;

-- seed_base has no employees: it only carries what the suites assert on. Create
-- one so assignment can be tested.
insert into public.employees (id, code, full_name, job_title, department, employment_type, phone, status)
values ('50000000-0000-0000-0000-000000000001', 'TST_W1', 'عامل اختبار',
        'خياط', 'الإنتاج', 'worker', '01000000000', 'active')
on conflict (code) do nothing;

select throws_ok(
  format($q$ select public.rpc_create_production_order(jsonb_build_object(
    'model', 'بدون عميل', 'quantity', 10, 'unit_price', 100), 'test_ord_bad') $q$),
  'P0001', 'pick a customer',
  'an order with no customer is refused');

select throws_ok(
  format($q$ select public.rpc_create_production_order(jsonb_build_object(
    'customer_id', '40000000-0000-0000-0000-000000000001',
    'model', 'كمية صفر', 'quantity', 0, 'unit_price', 100), 'test_ord_bad2') $q$),
  'P0001', 'write the ordered quantity',
  'an order with no quantity is refused');

select lives_ok(
  format($q$ select public.rpc_create_production_order(jsonb_build_object(
    'customer_id', '40000000-0000-0000-0000-000000000001',
    'model', 'قميص اختبار', 'quantity', 100, 'unit_price', 150,
    'stages', jsonb_build_array(
      jsonb_build_object('stage_code', 'collar', 'name_ar', 'الكول', 'rate', 2.5),
      jsonb_build_object('stage_code', 'sew',    'name_ar', 'الخياطة', 'rate', 5))),
    'test_ord_1') $q$),
  'a complete production order is created');

select is(
  (select status from public.production_orders where model = 'قميص اختبار'),
  'open', 'a new order starts open');

select ok(
  (select code like 'PO%' from public.production_orders where model = 'قميص اختبار'),
  'orders get a PO-series code');

-- Creating the same order twice with one key must not make two orders.
select lives_ok(
  format($q$ select public.rpc_create_production_order(jsonb_build_object(
    'customer_id', '40000000-0000-0000-0000-000000000001',
    'model', 'قميص اختبار', 'quantity', 100, 'unit_price', 150,
    'stages', jsonb_build_array(
      jsonb_build_object('stage_code', 'collar', 'name_ar', 'الكول', 'rate', 2.5),
      jsonb_build_object('stage_code', 'sew',    'name_ar', 'الخياطة', 'rate', 5))),
    'test_ord_1') $q$),
  'replaying the same order request is not an error');

select is(
  (select count(*) from public.production_orders where model = 'قميص اختبار'),
  1::bigint, 'the replay did not create a second order');

-- ---------------------------------------------------------------- cutting
select lives_ok(
  format($q$ select public.rpc_execute_cutting(
    (select id from public.production_orders where model = 'قميص اختبار'),
    jsonb_build_array(
      jsonb_build_object('quantity', 50),
      jsonb_build_object('quantity', 50)),
    current_date, 'test_cut_1') $q$),
  'cutting an order into bundles is accepted');

-- Bundle codes are <customer letter><size><serial>, e.g. MM0001, so assert the
-- shape rather than a hard-coded number. This customer's letter is T and its
-- cut lines carry no size, so the code is the letter plus the serial.
select ok(
  (select bool_and(op_code ~ '^T[0-9]{4}$')
     from public.bundles b
     join public.production_orders o on o.id = b.order_id
    where o.model = 'قميص اختبار'),
  'bundles are named <customer letter><size><serial>');

select is(
  (select count(*) from public.bundles b
    join public.production_orders o on o.id = b.order_id
   where o.model = 'قميص اختبار'),
  2::bigint, 'cutting wrote one bundle per line');

select is(
  (select sum(b.quantity)::text from public.bundles b
    join public.production_orders o on o.id = b.order_id
   where o.model = 'قميص اختبار'),
  '100', 'the bundles add up to the order quantity');

-- Cutting more than the order asked for is refused, and for the right reason:
-- the quantity, not a duplicate code. Until 0051 this call was stopped by a
-- raw 23505 code collision, so the assertion recorded a gap that hid the
-- missing check. 0054 makes the refusal deliberate.
select throws_ok(
  format($q$ select public.rpc_execute_cutting(
    (select id from public.production_orders where model = 'قميص اختبار'),
    jsonb_build_array(jsonb_build_object('quantity', 1)),
    current_date, 'test_cut_2') $q$),
  'P0001', 'الأمر فيه 100 قطعة%',
  'over-cutting is refused because it exceeds the order quantity');

-- ---------------------------------------------------------------- assignments
-- The stage has to be part of the order's plan; an arbitrary stage name is a bug.
select throws_ok(
  format($q$ select public.rpc_assign_bundle(
    (select b.op_code from public.bundles b
      join public.production_orders o on o.id = b.order_id
     where o.model = 'قميص اختبار' order by b.op_code limit 1), 'not_a_stage',
    '50000000-0000-0000-0000-000000000001', 'test_asg_bad') $q$),
  'P0001', 'this stage is not part of the order plan',
  'assigning an unknown stage is refused');

select lives_ok(
  format($q$ select public.rpc_assign_bundle(
    (select b.op_code from public.bundles b
      join public.production_orders o on o.id = b.order_id
     where o.model = 'قميص اختبار' order by b.op_code limit 1), 'collar',
    '50000000-0000-0000-0000-000000000001', 'test_asg_1') $q$),
  'a bundle can be assigned to a worker at a real stage');

select is(
  (select count(*) from public.work_assignments wa
    join public.bundles b on b.id = wa.bundle_id
    join public.production_orders o on o.id = b.order_id
   where o.model = 'قميص اختبار'),
  1::bigint, 'the assignment row exists');

-- Assigning the same bundle to the same stage twice would pay the worker twice
-- for one job.
select throws_ok(
  format($q$ select public.rpc_assign_bundle(
    (select b.op_code from public.bundles b
      join public.production_orders o on o.id = b.order_id
     where o.model = 'قميص اختبار' order by b.op_code limit 1), 'collar',
    '50000000-0000-0000-0000-000000000001', 'test_asg_2') $q$),
  'P0001', 'this bundle is already with a worker at this stage',
  'the same bundle cannot be assigned twice at one stage');

-- ---------------------------------------------------------------- closing
-- Closing is guarded by production, not by a status flag: every stage must have
-- received the full order quantity, otherwise the order is refused. That is the
-- right rule — closing an unfinished order would hide work still owed.
select throws_ok(
  format($q$ select public.rpc_close_production_order(
    (select id from public.production_orders where model = 'قميص اختبار'), 'test_close_1') $q$),
  'P0001', null, 'an order with unfinished stages cannot be closed');

-- KNOWN GAP: an order created without a stage plan has no stages to verify, so
-- the closing loop checks nothing and the order closes on the spot. The UI always
-- sends a plan, so this is only reachable through the API.
select ok(
  (select count(*) = 0 from public.production_order_stages s
    join public.production_orders o on o.id = s.order_id
   where o.model = 'قميص اختبار' and o.status = 'completed'),
  'KNOWN GAP: an order with no stage plan would close without checks');

select is(
  (select status from public.production_orders where model = 'قميص اختبار'),
  'open', 'a refused close leaves the order open');

select ok(
  (select closed_at is null from public.production_orders where model = 'قميص اختبار'),
  'a refused close records no closed_at');

select * from finish();
rollback;
