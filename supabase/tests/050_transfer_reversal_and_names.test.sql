-- 0118 — إلغاء التحويل، منع تكرار الأسماء، ورصيد كل مخزن.
begin;
select plan(13);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.items (id, code, name, category, base_unit)
values ('b0500000-0000-0000-0000-000000000101', 'T50_I1', 'صنف 50-1', 'thread', 'قطعة');

insert into public.warehouses (id, code, name, kind)
values ('b0500000-0000-0000-0000-0000000000a1', 'T50_WH2', 'مخزن 50-2', 'finished_goods');

insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
   unit_cost, ownership, source_type, created_by)
values
  (current_date, 'opening', 'in', 'b0500000-0000-0000-0000-000000000101',
   public.fn_warehouse_for('factory_consumables'), 10, 'قطعة', 5,
   'factory', 'opening', auth.uid());

create temp table t50_move as
select public.rpc_move_stock(
  'b0500000-0000-0000-0000-000000000101',
  public.fn_warehouse_for('factory_consumables'),
  'b0500000-0000-0000-0000-0000000000a1',
  4, current_date, 'تحويل 50', 't50-move') as m;

select is(
  (select count(*) from public.v_ui_stock_by_warehouse
    where item_id = 'b0500000-0000-0000-0000-000000000101'),
  2::bigint,
  'A: شاشة الرصيد تعرض سطرًا لكل مخزن');

select is(
  (select sum(quantity) from public.v_ui_stock_by_warehouse
    where item_id = 'b0500000-0000-0000-0000-000000000101'),
  10.000::numeric,
  'A: مجموع المخازن يساوي الرصيد الكلي');

select is(
  (select quantity from public.v_ui_stock_by_warehouse
    where item_id = 'b0500000-0000-0000-0000-000000000101'
      and warehouse_id = 'b0500000-0000-0000-0000-0000000000a1'),
  4.000::numeric,
  'A: مخزن الوجهة يعرض 4');

select lives_ok(
  format($q$ select public.rpc_void_stock_transfer(%L, 'إلغاء التحويل 50', 't50-void') $q$,
    (select (m ->> 'transfer_group_id')::uuid from t50_move)),
  'B: إلغاء التحويل ينجح');

select is(
  public.fn_on_hand('b0500000-0000-0000-0000-000000000101', 'factory', null),
  10.000::numeric,
  'B: إجمالي المخزون لا يتغير بالإلغاء');

select is(
  (select coalesce(sum(case when direction = 'in' then quantity else -quantity end), 0)
     from public.inventory_transactions
    where item_id = 'b0500000-0000-0000-0000-000000000101'
      and warehouse_id = public.fn_warehouse_for('factory_consumables')),
  10.000::numeric,
  'B: مخزن المصدر يرجع 10');

select is(
  (select coalesce(sum(case when direction = 'in' then quantity else -quantity end), 0)
     from public.inventory_transactions
    where item_id = 'b0500000-0000-0000-0000-000000000101'
      and warehouse_id = 'b0500000-0000-0000-0000-0000000000a1'),
  0.000::numeric,
  'B: مخزن الوجهة يرجع صفرًا');

select is(
  (select count(*) from public.v_ui_stock_moves
    where transfer_group_id = (select (m ->> 'transfer_group_id')::uuid from t50_move)
      and reversed),
  2::bigint,
  'B: ساقا التحويل الأصليتان معلّمتان كمعكوسين');

select throws_ok(
  format($q$ select public.rpc_void_stock_transfer(%L, 'إلغاء تاني', 't50-void-2') $q$,
    (select (m ->> 'transfer_group_id')::uuid from t50_move)),
  'P0001', 'this transfer was already reversed',
  'B: لا يُلغى التحويل مرتين');

select throws_ok(
  $$ insert into public.items (code, name, category, base_unit)
     values ('T50_DUP', '  صنف 50-1  ', 'thread', 'قطعة') $$,
  'P0001', 'an item with the same name and type already exists',
  'C: الاسم المكرر (مع اختلاف المسافات) يُرفض');

select lives_ok(
  $$ select public.fn_fabric_item('لون 50', 'قطن', 'متر') $$,
  'C: قماش بلون جديد يُنشأ');

select lives_ok(
  $$ select public.fn_fabric_item('لون 50', 'كتان', 'متر') $$,
  'C: نفس اللون بنوع قماش مختلف مسموح');

select is(
  (select count(*) from public.items where lower(btrim(name)) = 'لون 50'),
  2::bigint,
  'C: النوعان موجودان كصنفين مستقلين');

select * from finish();
rollback;
