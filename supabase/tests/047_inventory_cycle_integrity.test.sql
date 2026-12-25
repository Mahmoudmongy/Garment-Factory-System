-- 0115 — سلامة الدورة المخزنية: تعدد المخازن، تكرار الإرسال، وربط العميل.
begin;
select plan(29);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values ('b0470000-0000-0000-0000-0000000000c1', 'T47_C1', 'عميل 47-1'),
       ('b0470000-0000-0000-0000-0000000000c2', 'T47_C2', 'عميل 47-2');

insert into public.production_orders (id, code, customer_id, model, quantity, order_date, status)
values ('b0470000-0000-0000-0000-000000000011', 'T47_O1',
        'b0470000-0000-0000-0000-0000000000c1', 'موديل 47-1', 100, current_date, 'open'),
       ('b0470000-0000-0000-0000-000000000012', 'T47_O2',
        'b0470000-0000-0000-0000-0000000000c2', 'موديل 47-2', 100, current_date, 'open');

insert into public.items (id, code, name, category, base_unit, default_cost)
values ('b0470000-0000-0000-0000-000000000101', 'T47_I1', 'صنف 47-1', 'thread', 'قطعة', 1),
       ('b0470000-0000-0000-0000-000000000102', 'T47_I2', 'صنف 47-2', 'thread', 'قطعة', 1),
       ('b0470000-0000-0000-0000-000000000103', 'T47_I3', 'صنف 47-3', 'thread', 'قطعة', 1),
       ('b0470000-0000-0000-0000-000000000104', 'T47_I4', 'صنف 47-4', 'thread', 'قطعة', 1),
       ('b0470000-0000-0000-0000-000000000105', 'T47_I5', 'صنف 47-5', 'button', 'قطعة', 1),
       ('b0470000-0000-0000-0000-000000000106', 'T47_FAB', 'قماش 47', 'fabric', 'متر', 1);

insert into public.warehouses (id, code, name, kind)
values ('b0470000-0000-0000-0000-0000000000a1', 'T47_WH2', 'مخزن 47 الثاني', 'factory_consumables');

-- ---------------------------------------------------------------- A: multi-warehouse issue
insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
   ownership, source_type, created_by)
values
  (current_date, 'opening', 'in', 'b0470000-0000-0000-0000-000000000101',
   public.fn_warehouse_for('factory_consumables'), 100, 'قطعة',
   'factory', 'opening', auth.uid());

select lives_ok(
  $$ select public.rpc_move_stock(
       'b0470000-0000-0000-0000-000000000101',
       public.fn_warehouse_for('factory_consumables'),
       'b0470000-0000-0000-0000-0000000000a1',
       100, current_date, 'T47 نقل', 't47-move') $$,
  'A: نقل المخزون إلى مخزن مصنع ثانٍ ينجح');

select is(
  (select count(*) from public.inventory_transactions
    where item_id = 'b0470000-0000-0000-0000-000000000101'
      and txn_type = 'transfer'),
  2::bigint,
  'A: التحويل يكتب سطرين مترابطين');

select lives_ok(
  $$ select public.rpc_issue_supplies(
       'b0470000-0000-0000-0000-000000000011', current_date,
       '[{"item_id":"b0470000-0000-0000-0000-000000000101","quantity":10,"owner":"factory"}]'::jsonb,
       'T47 صرف', 't47-issue') $$,
  'A: صرف صنف موجود في مخزن مصنع ثانٍ ينجح');

select is(
  (select warehouse_id from public.inventory_transactions
    where item_id = 'b0470000-0000-0000-0000-000000000101'
      and txn_type = 'issue' order by seq desc limit 1),
  'b0470000-0000-0000-0000-0000000000a1'::uuid,
  'A: الصرف يخصم من المخزن الذي يحمل الرصيد فعلًا');

select is(
  (select quantity from public.v_ui_stock
    where item_id = 'b0470000-0000-0000-0000-000000000101'),
  90.000::numeric,
  'A: شاشة الرصيد تعرض 90 بعد الصرف');

-- ---------------------------------------------------------------- B: same item, two owners
insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
   ownership, customer_id, source_type, created_by)
values
  (current_date, 'opening', 'in', 'b0470000-0000-0000-0000-000000000102',
   public.fn_warehouse_for('factory_consumables'), 100, 'قطعة',
   'factory', null, 'opening', auth.uid()),
  (current_date, 'opening', 'in', 'b0470000-0000-0000-0000-000000000102',
   public.fn_warehouse_for('customer_fabric'), 10, 'قطعة',
   'customer', 'b0470000-0000-0000-0000-0000000000c1', 'opening', auth.uid());

select lives_ok(
  $$ select public.rpc_issue_supplies(
       'b0470000-0000-0000-0000-000000000011', current_date,
       '[{"item_id":"b0470000-0000-0000-0000-000000000102","quantity":100,"owner":"factory"},
         {"item_id":"b0470000-0000-0000-0000-000000000102","quantity":10,"owner":"customer"}]'::jsonb,
       'T47 ملكيتين', 't47-owners') $$,
  'B: سطران لنفس الصنف بملكيتين مختلفتين ينجحان');

select throws_ok(
  $$ select public.rpc_issue_supplies(
       'b0470000-0000-0000-0000-000000000011', current_date,
       '[{"item_id":"b0470000-0000-0000-0000-000000000102","quantity":0,"owner":"factory"}]'::jsonb,
       'T47 صفر', 't47-zero') $$,
  'P0001', 'quantity must be greater than zero',
  'B: كمية صفر تُرفض قبل أي حركة');

select is(
  public.fn_on_hand('b0470000-0000-0000-0000-000000000102', 'factory', null),
  0.000::numeric,
  'B: رصيد المصنع للصنف صفر بعد صرف 100');

select is(
  public.fn_on_hand('b0470000-0000-0000-0000-000000000102', 'customer',
    'b0470000-0000-0000-0000-0000000000c1'),
  0.000::numeric,
  'B: رصيد العميل للصنف صفر بعد صرف 10');

-- ---------------------------------------------------------------- C: purchase replay
select is(
  public.rpc_purchase_supplies(
    (select id from public.financial_accounts where code = 'CASH1'), current_date,
    '[{"item_id":"b0470000-0000-0000-0000-000000000103","quantity":100,"unit_cost":10}]'::jsonb,
    0, null, null, null, null, '{}'::jsonb, 't47-buy', null, null)->>'id',
  public.rpc_purchase_supplies(
    (select id from public.financial_accounts where code = 'CASH1'), current_date,
    '[{"item_id":"b0470000-0000-0000-0000-000000000103","quantity":100,"unit_cost":10}]'::jsonb,
    0, null, null, null, null, '{}'::jsonb, 't47-buy', null, null)->>'id',
  'C: إعادة إرسال الشراء بنفس المفتاح ترجع نفس رقم الشراء');

select is(
  (select count(*) from public.purchases where idempotency_key = 't47-buy'),
  1::bigint,
  'C: مفتاح الشراء لا ينشئ مستندًا ثانيًا');

select is(
  (select coalesce(sum(quantity), 0) from public.inventory_transactions
    where item_id = 'b0470000-0000-0000-0000-000000000103' and direction = 'in'),
  100.000::numeric,
  'C: المخزون استلم 100 قطعة لا 200');

select is(
  (select coalesce(sum(amount), 0) from public.financial_transactions t
    join public.purchases p on p.id = t.source_id
   where p.idempotency_key = 't47-buy' and t.direction = 'out'),
  1000.00::numeric,
  'C: الخزنة خرجت 1000 جنيه لا 2000');

-- ---------------------------------------------------------------- D: fabric receipt replay
select is(
  public.rpc_receive_customer_fabric(
    'b0470000-0000-0000-0000-0000000000c1', current_date,
    '[{"item_id":"b0470000-0000-0000-0000-000000000106","quantity":10}]'::jsonb,
    'T47 قماش', 't47-fab-in')->>'id',
  public.rpc_receive_customer_fabric(
    'b0470000-0000-0000-0000-0000000000c1', current_date,
    '[{"item_id":"b0470000-0000-0000-0000-000000000106","quantity":10}]'::jsonb,
    'T47 قماش', 't47-fab-in')->>'id',
  'D: إعادة استلام القماش بنفس المفتاح ترجع نفس الحركة');

select is(
  public.fn_on_hand('b0470000-0000-0000-0000-000000000106', 'customer',
    'b0470000-0000-0000-0000-0000000000c1'),
  10.000::numeric,
  'D: رصيد قماش العميل 10 لا 20');

select is(
  (select count(*) from public.fabric_movements
    where idempotency_key = 't47-fab-in'),
  1::bigint,
  'D: حركة استلام واحدة فقط');

-- ---------------------------------------------------------------- E: fabric return replay
select is(
  public.rpc_return_customer_fabric(
    'b0470000-0000-0000-0000-0000000000c1', current_date,
    '[{"item_id":"b0470000-0000-0000-0000-000000000106","quantity":4}]'::jsonb,
    'T47 مرتجع', 't47-fab-out')->>'id',
  public.rpc_return_customer_fabric(
    'b0470000-0000-0000-0000-0000000000c1', current_date,
    '[{"item_id":"b0470000-0000-0000-0000-000000000106","quantity":4}]'::jsonb,
    'T47 مرتجع', 't47-fab-out')->>'id',
  'E: إعادة مرتجع القماش بنفس المفتاح ترجع نفس الحركة');

select is(
  public.fn_on_hand('b0470000-0000-0000-0000-000000000106', 'customer',
    'b0470000-0000-0000-0000-0000000000c1'),
  6.000::numeric,
  'E: رصيد قماش العميل 6 لا 2');

select is(
  (select count(*) from public.fabric_movements
    where idempotency_key = 't47-fab-out'),
  1::bigint,
  'E: حركة مرتجع واحدة فقط');

-- ---------------------------------------------------------------- F: order/customer link
select throws_ok(
  $$ select public.rpc_receive_customer_supplies(
       'b0470000-0000-0000-0000-0000000000c1', current_date,
       '[{"item_id":"b0470000-0000-0000-0000-000000000105","quantity":1}]'::jsonb,
       'b0470000-0000-0000-0000-000000000012', 'T47 أمر غلط', 't47-wrong-order') $$,
  'P0001', 'the order belongs to another customer',
  'F: استلام مستلزمات عميل على أمر عميل آخر يُرفض');

-- ---------------------------------------------------------------- G: duplicate lines + fabric view
select lives_ok(
  $$ select public.rpc_receive_customer_supplies(
       'b0470000-0000-0000-0000-0000000000c2', current_date,
       '[{"item_id":"b0470000-0000-0000-0000-000000000105","quantity":5},
         {"item_id":"b0470000-0000-0000-0000-000000000105","quantity":5}]'::jsonb,
       'b0470000-0000-0000-0000-000000000012', 'T47 سطرين', 't47-two-lines') $$,
  'G: سطران لنفس الصنف في استلام واحد ينجحان');

select is(
  public.fn_on_hand('b0470000-0000-0000-0000-000000000105', 'customer',
    'b0470000-0000-0000-0000-0000000000c2'),
  10.000::numeric,
  'G: الرصيد 10 من السطرين');

select is(
  (select meters from public.v_customer_fabric
    where customer_id = 'b0470000-0000-0000-0000-0000000000c2'
      and item_id = 'b0470000-0000-0000-0000-000000000105'),
  10.000::numeric,
  'G: تقرير قماش العميل لا يضاعف الرصيد');

select is(
  (select quantity from public.v_ui_fabric
    where customer_id = 'b0470000-0000-0000-0000-0000000000c2'
      and item_id = 'b0470000-0000-0000-0000-000000000105'),
  10.000::numeric,
  'G: شاشة قماش العميل تطابق التقرير');

-- ---------------------------------------------------------------- H: latest cost
select public.rpc_purchase_supplies(
  (select id from public.financial_accounts where code = 'CASH1'), current_date - 1,
  '[{"item_id":"b0470000-0000-0000-0000-000000000104","quantity":10,"unit_cost":10}]'::jsonb,
  0, null, null, null, null, '{}'::jsonb, 't47-cost-1', null, null);
select public.rpc_purchase_supplies(
  (select id from public.financial_accounts where code = 'CASH1'), current_date,
  '[{"item_id":"b0470000-0000-0000-0000-000000000104","quantity":10,"unit_cost":5}]'::jsonb,
  0, null, null, null, null, '{}'::jsonb, 't47-cost-2', null, null);

select is(
  (select last_cost from public.v_supply_stock
    where item_id = 'b0470000-0000-0000-0000-000000000104'),
  5.00::numeric,
  'H: آخر تكلفة شراء 5 وليست أعلى تكلفة 10');

-- ---------------------------------------------------------------- I: unsupported kind
select throws_ok(
  $$ select public.rpc_create_warehouse('T47 باد', 'returns', 't47-bad-kind') $$,
  'P0001', 'unsupported warehouse kind: returns',
  'I: نوع المخزن غير المدعوم يُرفض برسالة واضحة');


-- ---------------------------------------------------------------- H2: voided purchase cost
insert into public.items (id, code, name, category, base_unit, default_cost)
values ('b0470000-0000-0000-0000-000000000107', 'T47_I6', 'صنف 47-6', 'thread', 'قطعة', 1);

select public.rpc_purchase_supplies(
  (select id from public.financial_accounts where code = 'CASH1'), current_date - 2,
  '[{"item_id":"b0470000-0000-0000-0000-000000000107","quantity":10,"unit_cost":10}]'::jsonb,
  0, null, null, null, null, '{}'::jsonb, 't47-void-1', null, null);

create temp table t47_cost as
  select public.rpc_purchase_supplies(
    (select id from public.financial_accounts where code = 'CASH1'), current_date - 1,
    '[{"item_id":"b0470000-0000-0000-0000-000000000107","quantity":10,"unit_cost":99}]'::jsonb,
    0, null, null, null, null, '{}'::jsonb, 't47-void-2', null, null)->>'id' as pid2;

select public.rpc_void_purchase((select pid2::uuid from t47_cost),
  'T47 إلغاء تكلفة', 't47-void-cost');

select is(
  (select last_cost from public.v_supply_stock
    where item_id = 'b0470000-0000-0000-0000-000000000107'),
  10.00::numeric,
  'H2: آخر تكلفة تتجاهل شراءً ملغيًا');

select public.rpc_issue_supplies(
  'b0470000-0000-0000-0000-000000000011', current_date,
  '[{"item_id":"b0470000-0000-0000-0000-000000000107","quantity":1,"owner":"factory"}]'::jsonb,
  'T47 تكلفة صرف', 't47-issue-cost');

select is(
  (select unit_cost from public.inventory_transactions
    where item_id = 'b0470000-0000-0000-0000-000000000107'
      and txn_type = 'issue' order by seq desc limit 1),
  10.00::numeric,
  'H2: الصرف يختم تكلفة الشراء الساري لا الملغي');

-- ---------------------------------------------------------------- J: kind change with stock
insert into public.warehouses (id, code, name, kind)
values ('b0470000-0000-0000-0000-0000000000a3', 'T47_WH3', 'مخزن 47 الثالث', 'factory_consumables');

insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
   ownership, source_type, created_by)
values
  (current_date, 'opening', 'in', 'b0470000-0000-0000-0000-000000000107',
   'b0470000-0000-0000-0000-0000000000a3', 1, 'قطعة',
   'factory', 'opening', auth.uid());

select throws_ok(
  $$ select public.rpc_update_warehouse(
       'b0470000-0000-0000-0000-0000000000a3', null, 'customer_fabric', 't47-kind') $$,
  'P0001', 'warehouse has stock movements; create a new warehouse instead of changing its kind',
  'J: تغيير نوع مخزن فيه حركات يُرفض');

select * from finish();
rollback;
