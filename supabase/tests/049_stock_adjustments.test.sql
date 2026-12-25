-- 0117 — تسوية المخزون والرصيد الافتتاحي.
begin;
select plan(13);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.items (id, code, name, category, base_unit)
values ('b0490000-0000-0000-0000-000000000101', 'T49_I1', 'صنف 49-1', 'thread', 'قطعة'),
       ('b0490000-0000-0000-0000-000000000102', 'T49_I2', 'صنف 49-2', 'thread', 'قطعة');

create temp table t49_open as
select public.rpc_adjust_stock(
  current_date, 'opening',
  jsonb_build_array(jsonb_build_object(
    'item_id', 'b0490000-0000-0000-0000-000000000101',
    'warehouse_id', public.fn_warehouse_for('factory_consumables'),
    'quantity', 5, 'unit_cost', 7)),
  'رصيد افتتاحي 49', 't49-open') as a;

select is(
  public.fn_on_hand('b0490000-0000-0000-0000-000000000101', 'factory', null),
  5.000::numeric,
  'A: الرصيد الافتتاحي يزيد المخزون');

select is(
  (select lines_count || '/' || to_char(net_quantity, 'FM999999990.000')
     from public.v_ui_stock_adjustments
    where code = (select a ->> 'code' from t49_open)),
  '1/5.000',
  'A: مستند الافتتاحي يظهر بسطر واحد وكمية موجبة');

select lives_ok(
  format($q$ select public.rpc_adjust_stock(
    current_date, 'adjustment',
    jsonb_build_array(jsonb_build_object(
      'item_id', 'b0490000-0000-0000-0000-000000000101',
      'warehouse_id', public.fn_warehouse_for('factory_consumables'),
      'quantity', -2)),
    'تسوية نقص 49', 't49-adj') $q$),
  'A: تسوية النقص تنجح');

select is(
  public.fn_on_hand('b0490000-0000-0000-0000-000000000101', 'factory', null),
  3.000::numeric,
  'A: تسوية النقص تخصم من المخزون');

select lives_ok(
  $$ select public.rpc_void_stock_adjustment(
       (select id from public.stock_adjustments where idempotency_key = 't49-adj'),
       'إلغاء التسوية', 't49-void-adj') $$,
  'A: إلغاء التسوية ينجح');

select is(
  public.fn_on_hand('b0490000-0000-0000-0000-000000000101', 'factory', null),
  5.000::numeric,
  'A: إلغاء تسوية النقص يرجع الكمية');

select lives_ok(
  $$ select public.rpc_void_stock_adjustment(
       (select id from public.stock_adjustments where idempotency_key = 't49-open'),
       'إلغاء الافتتاحي', 't49-void-open') $$,
  'A: إلغاء الرصيد الافتتاحي ينجح');

select is(
  public.fn_on_hand('b0490000-0000-0000-0000-000000000101', 'factory', null),
  0.000::numeric,
  'A: إلغاء الافتتاحي يرجع المخزون صفرًا');

select throws_ok(
  $$ select public.rpc_adjust_stock(
       current_date, 'opening',
       jsonb_build_array(jsonb_build_object(
         'item_id', 'b0490000-0000-0000-0000-000000000102',
         'warehouse_id', public.fn_warehouse_for('factory_consumables'),
         'quantity', -1)),
       'افتتاحي سالب', 't49-neg-open') $$,
  'P0001', 'opening balance cannot be negative',
  'B: الرصيد الافتتاحي لا يقبل النقص');

select throws_ok(
  $$ select public.rpc_adjust_stock(
       current_date, 'adjustment',
       jsonb_build_array(jsonb_build_object(
         'item_id', 'b0490000-0000-0000-0000-000000000102',
         'warehouse_id', public.fn_warehouse_for('factory_consumables'),
         'quantity', -1)),
       'نقص أكبر من الرصيد', 't49-over') $$,
  'P0001', 'requested quantity of صنف 49-2 is more than the balance',
  'B: لا يمكن خصم أكثر من الرصيد');

select throws_ok(
  $$ select public.rpc_adjust_stock(
       current_date, 'adjustment',
       jsonb_build_array(jsonb_build_object(
         'item_id', 'b0490000-0000-0000-0000-000000000102',
         'warehouse_id', public.fn_warehouse_for('customer_fabric'),
         'quantity', 1)),
       'مخزن عميل', 't49-customer-wh') $$,
  'P0001', 'the warehouse must be an active factory warehouse',
  'B: التسوية لا تُطبق على مخزن قماش العملاء');

select throws_ok(
  $$ select public.rpc_adjust_stock(
       current_date, 'adjustment',
       jsonb_build_array(jsonb_build_object(
         'item_id', 'b0490000-0000-0000-0000-000000000102',
         'warehouse_id', public.fn_warehouse_for('factory_consumables'),
         'quantity', 0)),
       'صفر', 't49-zero') $$,
  'P0001', 'quantity cannot be zero',
  'B: الكمية صفر تُرفض');

select public.rpc_adjust_stock(
  current_date, 'opening',
  jsonb_build_array(jsonb_build_object(
    'item_id', 'b0490000-0000-0000-0000-000000000102',
    'warehouse_id', public.fn_warehouse_for('factory_consumables'),
    'quantity', 5)),
  'افتتاحي للاستهلاك', 't49-open2');
select public.rpc_adjust_stock(
  current_date, 'adjustment',
  jsonb_build_array(jsonb_build_object(
    'item_id', 'b0490000-0000-0000-0000-000000000102',
    'warehouse_id', public.fn_warehouse_for('factory_consumables'),
    'quantity', -5)),
  'استهلاك كامل', 't49-use2');

select throws_ok(
  $$ select public.rpc_void_stock_adjustment(
       (select id from public.stock_adjustments where idempotency_key = 't49-open2'),
       'إلغاء بعد الاستهلاك', 't49-void-open2') $$,
  'P0001', 'cannot void the adjustment: part of the added stock was already consumed',
  'C: لا يُلغى رصيد افتتاحي استُهلك');

select * from finish();
rollback;
