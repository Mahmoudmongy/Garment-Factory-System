-- End-to-end SQL acceptance for line-level garment delivery and customer returns.
begin;
select plan(46);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- Monthly overhead is shared by every order finished in the same month, so the
-- absolute figures below (100 pool, 10/40 and 30/40 shares) only hold in a month
-- this suite owns. A shared database already carries overhead and finished
-- pieces in the current month, which silently changed the denominator. Pin the
-- whole overhead scenario to one dedicated month instead.
create temp table tst_month on commit drop as
select date '2001-03-01' as m;

insert into public.customers (id, code, name, op_letter)
values ('41000000-0000-0000-0000-000000000001', 'RET_CUS', 'عميل مرتجعات اختبار', 'R')
on conflict (id) do nothing;

insert into public.employees (id, code, full_name, job_title, department, employment_type, phone, status)
values ('51000000-0000-0000-0000-000000000001', 'RET_EMP', 'عامل مرتجعات اختبار',
        'خياط', 'الإنتاج', 'worker', '01000000001', 'active')
on conflict (id) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, order_date, status, created_by)
values
  ('61000000-0000-0000-0000-000000000001', 'RET_PO_1',
   '41000000-0000-0000-0000-000000000001', 'قميص مرتجعات', 100, 10,
   current_date, 'open', '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.production_order_stages
  (order_id, seq, stage_code, name_ar, rate, depends_on)
values
  ('61000000-0000-0000-0000-000000000001', 1, 'finish', 'التشطيب', 5, '{}')
on conflict (order_id, stage_code) do nothing;

insert into public.bundles
  (id, order_id, op_code, quantity, color, size, status, created_by)
values
  ('71000000-0000-0000-0000-000000000001',
   '61000000-0000-0000-0000-000000000001', 'RET_BND_1', 10, 'أزرق', 'M', 'done',
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.work_assignments
  (id, bundle_id, stage_code, employee_id, quantity, rate, status, created_by)
values
  ('81000000-0000-0000-0000-000000000001',
   '71000000-0000-0000-0000-000000000001', 'finish',
   '51000000-0000-0000-0000-000000000001', 10, 5, 'open',
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

select is((select count(*)::integer from public.floor_signals
            where bundle_id='71000000-0000-0000-0000-000000000001' and kind='taken'),
          1, 'assignment insertion emits a money-free floor signal');

insert into public.work_receipts
  (id, assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
values
  ('91000000-0000-0000-0000-000000000001',
   '81000000-0000-0000-0000-000000000001', 10, 0, 0, 50,
   (select m from tst_month),
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

update public.work_assignments
   set status='received'
 where id='81000000-0000-0000-0000-000000000001';

select is((select count(*)::integer from public.floor_signals
            where bundle_id='71000000-0000-0000-0000-000000000001' and kind='received'),
          1, 'work receipt status change emits a floor signal');
select is((select count(*)::integer from pg_publication_tables
            where pubname='supabase_realtime' and schemaname='public'
              and tablename in ('production_order_stages','bundles','work_assignments','work_receipts','floor_signals')),
          5, 'the five operational tables remain published for realtime');
select is((select count(*)::integer from information_schema.columns
            where table_schema='public' and table_name='floor_signals'
              and column_name in ('amount','wage','rate','unit_price','piece_rate','salary')),
          0, 'floor signal payload schema contains no wage or price columns');

-- Second order completes 30 pieces in the same month. Together with the
-- 10 accepted pieces on the first order, it establishes a 10/40 vs 30/40
-- monthly overhead allocation denominator.
insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, order_date, status, created_by)
values
  ('62000000-0000-0000-0000-000000000002', 'RET_PO_2',
   '41000000-0000-0000-0000-000000000001', 'قميص توزيع المصروفات', 100, 30,
   current_date, 'open', '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;
insert into public.production_order_stages
  (order_id, seq, stage_code, name_ar, rate, depends_on)
values
  ('62000000-0000-0000-0000-000000000002', 1, 'finish', 'التشطيب', 0, '{}')
on conflict (order_id, stage_code) do nothing;
insert into public.bundles
  (id, order_id, op_code, quantity, color, size, status, created_by)
values
  ('72000000-0000-0000-0000-000000000002',
   '62000000-0000-0000-0000-000000000002', 'RET_BND_2', 30, 'أبيض', 'L', 'done',
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;
insert into public.work_assignments
  (id, bundle_id, stage_code, employee_id, quantity, rate, status, created_by)
values
  ('82000000-0000-0000-0000-000000000002',
   '72000000-0000-0000-0000-000000000002', 'finish',
   '51000000-0000-0000-0000-000000000001', 30, 0, 'open',
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;
insert into public.work_receipts
  (id, assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
values
  ('92000000-0000-0000-0000-000000000002',
   '82000000-0000-0000-0000-000000000002', 30, 0, 0, 0,
   (select m from tst_month),
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;
update public.work_assignments
   set status='received'
 where id='82000000-0000-0000-0000-000000000002';

-- Known cost-source fixtures: customer-owned material is excluded; factory
-- material, accepted wages, shipping and direct expense are counted once.
-- Monthly overhead is allocated by accepted final-stage pieces.
insert into public.items (id, code, name)
values ('a1000000-0000-0000-0000-000000000001', 'RET_ITEM', 'خامة اختبار')
on conflict (id) do nothing;
insert into public.warehouses (id, code, name)
values ('a2000000-0000-0000-0000-000000000001', 'RET_WH', 'مخزن اختبار')
on conflict (id) do nothing;
insert into public.financial_accounts (id, code, name)
values ('a3000000-0000-0000-0000-000000000001', 'RET_CASH', 'خزنة اختبار')
on conflict (id) do nothing;
insert into public.expense_categories (id, code, name_ar, is_overhead)
values
 ('a4000000-0000-0000-0000-000000000001', 'RET_DIRECT', 'مصروف مباشر اختبار', false),
 ('a4000000-0000-0000-0000-000000000002', 'RET_OVERHEAD', 'مصروف عام اختبار', true)
on conflict (id) do nothing;
insert into public.inventory_transactions
 (id, txn_type, direction, item_id, warehouse_id, quantity, unit, unit_cost,
  ownership, customer_id, production_order_id, source_type, created_by)
values
 ('a5000000-0000-0000-0000-000000000001', 'consumption', 'out',
  'a1000000-0000-0000-0000-000000000001', 'a2000000-0000-0000-0000-000000000001',
  2, 'متر', 10, 'factory', null,
  '61000000-0000-0000-0000-000000000001', 'production',
  '11111111-1111-1111-1111-111111111111'),
 ('a5000000-0000-0000-0000-000000000002', 'consumption', 'out',
  'a1000000-0000-0000-0000-000000000001', 'a2000000-0000-0000-0000-000000000001',
  3, 'متر', 100, 'customer', '41000000-0000-0000-0000-000000000001',
  '61000000-0000-0000-0000-000000000001', 'production',
  '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;
insert into public.expenses
 (id, code, category_id, account_id, amount, description, production_order_id,
  expense_date, status, created_by)
values
 ('a6000000-0000-0000-0000-000000000001', 'RET_EXP_DIRECT',
  'a4000000-0000-0000-0000-000000000001', 'a3000000-0000-0000-0000-000000000001',
  30, 'مصروف مباشر للأمر', '61000000-0000-0000-0000-000000000001',
  (select m from tst_month), 'active',
  '11111111-1111-1111-1111-111111111111'),
 ('a6000000-0000-0000-0000-000000000002', 'RET_EXP_OVERHEAD',
  'a4000000-0000-0000-0000-000000000002', 'a3000000-0000-0000-0000-000000000001',
  100, 'مصروف عام غير موزع', null,
  (select m from tst_month), 'active',
  '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;
insert into public.purchases
 (id, code, account_id, items_total, shipping, production_order_id, status, created_by)
values
 ('a7000000-0000-0000-0000-000000000001', 'RET_PUR_1',
  'a3000000-0000-0000-0000-000000000001', 0, 5,
  '61000000-0000-0000-0000-000000000001', 'active',
  '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

-- A delivery must persist the actual variant lines, not only the document total.
select lives_ok(
  $q$ select public.rpc_create_delivery_lines(
       '61000000-0000-0000-0000-000000000001',
       '[{"colour":"أزرق","size":"M","quantity":10}]'::jsonb,
       current_date, 'تسليم اختبار', 'ret_dlv_key_1') $q$,
  'line-level delivery is accepted');

select is(
  (select sum(quantity)::integer from public.delivery_lines
    where delivery_id = (select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001')),
  10, 'delivery line quantity equals the document quantity');

select is(
  (select color || '/' || size from public.delivery_lines
    where delivery_id = (select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001')
    limit 1),
  'أزرق/M', 'delivery line preserves colour and size');

select is(
  (select sum(ready_quantity)::integer from public.v_ui_delivery_ready
    where order_id='61000000-0000-0000-0000-000000000001'),
  10, 'delivery-ready view uses accepted final-stage receipts, not a nonexistent finished status');

-- A customer return is tied to that exact delivery line and is idempotent.
select lives_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001'),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001')
           limit 1),
         'quantity', 2, 'reason', 'مقاس غير مناسب', 'disposition', 'stock')),
       current_date, 'مرتجع جزئي', 'ret_return_key_1') $q$,
  'partial return is accepted');

select is(
  (select count(*)::integer from public.customer_returns
    where order_id='61000000-0000-0000-0000-000000000001' and status='active'),
  1, 'one active return document is recorded');

select is(
  (select returned_qty from public.v_ui_costing
    where order_id='61000000-0000-0000-0000-000000000001'),
  2, 'costing read model reports the actual returned quantity');

select is(
  (select actual_revenue from public.v_ui_costing
    where order_id='61000000-0000-0000-0000-000000000001'),
  800.00::numeric, 'actual revenue is net delivered quantity times unit price');
select is((select materials from public.v_ui_costing
            where order_id='61000000-0000-0000-0000-000000000001'),
          20.00::numeric, 'factory-owned materials are included and customer-owned material is excluded');
select is((select wages from public.v_ui_costing
            where order_id='61000000-0000-0000-0000-000000000001'),
          50.00::numeric, 'accepted stage wages are included once');
select is((select shipping from public.v_ui_costing
            where order_id='61000000-0000-0000-0000-000000000001'),
          5.00::numeric, 'shipping on an order-linked purchase is included');
select is((select direct_expenses from public.v_ui_costing
            where order_id='61000000-0000-0000-0000-000000000001'),
          30.00::numeric, 'order-linked direct expense is included');
select is((select total_cost from public.v_ui_costing
            where order_id='61000000-0000-0000-0000-000000000001'),
          130.00::numeric, 'total cost includes direct cost plus the documented monthly overhead share');
select is((select overhead from public.v_ui_costing
            where order_id='61000000-0000-0000-0000-000000000001'),
          25.00::numeric, 'first order receives 10/40 of the monthly overhead pool');
select is((select overhead from public.v_ui_costing
            where order_id='62000000-0000-0000-0000-000000000002'),
          75.00::numeric, 'second order receives 30/40 of the monthly overhead pool');
select is((select actual_profit from public.v_ui_costing
            where order_id='61000000-0000-0000-0000-000000000001'),
          670.00::numeric, 'actual profit uses net delivered revenue less full cost including overhead');

select is(
  (select ready_quantity from public.v_ui_orders
    where id='61000000-0000-0000-0000-000000000001'),
  2, 'stock disposition makes the returned quantity available for redelivery');

select throws_like(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001'),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001')
           limit 1),
         'quantity', 9, 'reason', 'كمية زائدة', 'disposition', 'scrap')),
       current_date, null, 'ret_return_too_many') $q$,
  'P0001', 'return quantity exceeds the unreturned quantity on the original delivery line',
  'return quantity cannot exceed the unreturned quantity on the original delivery');

select lives_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001'),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001')
           limit 1),
         'quantity', 2, 'reason', 'مقاس غير مناسب', 'disposition', 'stock')),
       current_date, 'مرتجع جزئي', 'ret_return_key_1') $q$,
  'same return request key replays safely');

select is(
  (select count(*)::integer from public.customer_returns
    where order_id='61000000-0000-0000-0000-000000000001'),
  1, 'idempotent replay does not duplicate the return document');

select throws_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001'),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001')
           limit 1),
         'quantity', 1, 'reason', 'تغيير الطلب', 'disposition', 'scrap')),
       current_date, 'طلب مختلف', 'ret_return_key_1') $q$,
  'P0001', 'the same key was already used with different data',
  'same idempotency key with a different body is rejected');

-- Returned stock may be delivered again, but the net revenue remains based on
-- delivered minus active returns. A later void must not create over-delivery.
select lives_ok(
  $q$ select public.rpc_create_delivery_lines(
       '61000000-0000-0000-0000-000000000001',
       '[{"colour":"أزرق","size":"M","quantity":2}]'::jsonb,
       current_date, 'إعادة تسليم مخزون مرتجع', 'ret_dlv_key_2') $q$,
  'stock return can be delivered again');

select is(
  (select actual_revenue from public.v_ui_costing
    where order_id='61000000-0000-0000-0000-000000000001'),
  1000.00::numeric, 'redelivery restores net delivered revenue');

select throws_like(
  $q$ select public.rpc_void_customer_return(
       (select id from public.customer_returns
         where order_id='61000000-0000-0000-0000-000000000001' and status='active'),
       'محاولة عكس بعد إعادة التسليم', 'ret_void_used') $q$,
  'P0001', 'cannot void this return because its uncredited stock allowance for أزرق/M has been used by a later delivery',
  'a stock return cannot be voided after its allowance has been consumed');

select is(
  (select expected_profit = 870.00::numeric
          and actual_profit = 870.00::numeric
          and overhead = 25.00::numeric
     from public.v_ui_costing
    where order_id='61000000-0000-0000-0000-000000000001'),
  true, 'expected and actual profit include the documented monthly overhead allocation after redelivery');

-- A caller must provide a stable idempotency key. Without one, a retry after
-- a lost HTTP response could create a second return document.
select throws_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001' order by code limit 1),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='61000000-0000-0000-0000-000000000001' order by code limit 1)
           limit 1),
         'quantity', 1, 'reason', 'اختبار مفتاح', 'disposition', 'scrap')),
       current_date, null, null) $q$,
  'P0001', 'an idempotency key is required for a customer return',
  'return creation requires an idempotency key');

-- An order without returns has zero returned quantity and no revenue before
-- the first delivery. A full scrap return reverses operational revenue, and
-- voiding that non-stock return restores it without touching stock capacity.
select is(
  (select returned_qty = 0 and actual_revenue = 0
     from public.v_ui_costing
    where order_id='62000000-0000-0000-0000-000000000002'),
  true, 'an order with no deliveries or returns has zero returned quantity and revenue');

select lives_ok(
  $q$ select public.rpc_create_delivery_lines(
       '62000000-0000-0000-0000-000000000002',
       '[{"colour":"أبيض","size":"L","quantity":10}]'::jsonb,
       current_date, 'تسليم كامل اختبار', 'ret_full_dlv_2') $q$,
  'second order can be partially delivered');

select is(
  (select finished = 30 and delivered = 10 and returned = 0 and actual_revenue = 1000
     from public.fn_order_costs(current_date, current_date)
    where order_id='62000000-0000-0000-0000-000000000002'),
  true, 'only delivered pieces count as revenue when accepted production exceeds delivery');

select lives_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='62000000-0000-0000-0000-000000000002'),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='62000000-0000-0000-0000-000000000002')
             and color='أبيض' and size='L' limit 1),
         'quantity', 10, 'reason', 'إرجاع كامل للاختبار', 'disposition', 'scrap')),
       current_date, 'مرتجع كامل', 'ret_full_return_2') $q$,
  'a full return can be recorded against its original delivery line');

select is(
  (select actual_revenue = 0 and returned_qty = 10
     from public.v_ui_costing
    where order_id='62000000-0000-0000-0000-000000000002'),
  true, 'a full active return reduces net delivered revenue to zero');

select lives_ok(
  $q$ select public.rpc_void_credit_note(
       (select id from public.credit_notes
         where customer_id='41000000-0000-0000-0000-000000000001' and status='active'),
       'عكس إشعار الإعدام قبل عكس المرتجع', 'ret_full_credit_void_2') $q$,
  'the automatic scrap credit note can be reversed first');

select lives_ok(
  $q$ select public.rpc_void_customer_return(
       (select id from public.customer_returns
         where order_id='62000000-0000-0000-0000-000000000002' and status='active'),
       'عكس مرتجع الإعدام للاختبار', 'ret_full_void_2') $q$,
  'a non-stock scrap return can be voided after its automatic credit note is reversed');

select is(
  (select actual_revenue = 1000 and returned_qty = 0
     from public.v_ui_costing
    where order_id='62000000-0000-0000-0000-000000000002'),
  true, 'voiding the full return restores operational revenue and clears active returned quantity');

-- A failure after the header and first line have been inserted must roll back
-- the complete transaction, leaving no partial return document or line.
select throws_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='62000000-0000-0000-0000-000000000002'),
       jsonb_build_array(
         jsonb_build_object(
           'delivery_line_id', (select id from public.delivery_lines
             where delivery_id=(select id from public.deliveries where order_id='62000000-0000-0000-0000-000000000002')
             and color='أبيض' and size='L' limit 1),
           'quantity', 1, 'reason', 'سطر صحيح', 'disposition', 'scrap'),
         jsonb_build_object(
           'delivery_line_id', '71999999-0000-0000-0000-000000000099'::uuid,
           'quantity', 1, 'reason', 'سطر غير موجود', 'disposition', 'scrap')),
       current_date, 'اختبار تراجع', 'ret_rollback_2') $q$,
  'P0001', 'this delivery line has no verified colour/size allocation',
  'a later invalid line aborts the entire return transaction');

select is(
  (select count(*)::integer from public.customer_returns
    where order_id='62000000-0000-0000-0000-000000000002'),
  1, 'a failed multi-line return leaves only the previously voided document');

-- Two variants on the same order expose the old order-wide void check bug:
-- an unused White/L return must not authorize voiding the already redelivered
-- Navy/M return.
insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, order_date, status, created_by)
values
  ('63000000-0000-0000-0000-000000000003', 'RET_PO_3',
   '41000000-0000-0000-0000-000000000001', 'قميص لونين', 100, 10,
   current_date, 'open', '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.production_order_stages
  (order_id, seq, stage_code, name_ar, rate, depends_on)
values
  ('63000000-0000-0000-0000-000000000003', 1, 'finish', 'التشطيب', 0, '{}')
on conflict (order_id, stage_code) do nothing;

insert into public.bundles
  (id, order_id, op_code, quantity, color, size, status, created_by)
values
  ('73000000-0000-0000-0000-000000000003', '63000000-0000-0000-0000-000000000003',
   'RET_BND_3A', 5, 'Navy', 'M', 'done', '11111111-1111-1111-1111-111111111111'),
  ('73000000-0000-0000-0000-000000000004', '63000000-0000-0000-0000-000000000003',
   'RET_BND_3B', 5, 'White', 'L', 'done', '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.work_assignments
  (id, bundle_id, stage_code, employee_id, quantity, rate, status, created_by)
values
  ('83000000-0000-0000-0000-000000000003', '73000000-0000-0000-0000-000000000003',
   'finish', '51000000-0000-0000-0000-000000000001', 5, 0, 'open',
   '11111111-1111-1111-1111-111111111111'),
  ('83000000-0000-0000-0000-000000000004', '73000000-0000-0000-0000-000000000004',
   'finish', '51000000-0000-0000-0000-000000000001', 5, 0, 'open',
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.work_receipts
  (id, assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
values
  ('93000000-0000-0000-0000-000000000003', '83000000-0000-0000-0000-000000000003',
   5, 0, 0, 0, (date_trunc('month', current_date) - interval '1 month')::date,
   '11111111-1111-1111-1111-111111111111'),
  ('93000000-0000-0000-0000-000000000004', '83000000-0000-0000-0000-000000000004',
   5, 0, 0, 0, (date_trunc('month', current_date) - interval '1 month')::date,
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

update public.work_assignments
   set status='received'
 where id in (
   '83000000-0000-0000-0000-000000000003',
   '83000000-0000-0000-0000-000000000004'
 );

select lives_ok(
  $q$ select public.rpc_create_delivery_lines(
       '63000000-0000-0000-0000-000000000003',
       '[{"colour":"Navy","size":"M","quantity":5},{"colour":"White","size":"L","quantity":5}]'::jsonb,
       current_date, 'تسليم لونين', 'ret_variant_dlv_3') $q$,
  'variant order accepts delivery lines for both colours');

select lives_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='63000000-0000-0000-0000-000000000003'),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='63000000-0000-0000-0000-000000000003')
             and color='Navy' and size='M' limit 1),
         'quantity', 5, 'reason', 'مرتجع كحلي', 'disposition', 'stock')),
       current_date, 'مرتجع كحلي', 'ret_variant_navy') $q$,
  'Navy/M stock return is recorded');

select lives_ok(
  $q$ select public.rpc_create_customer_return(
       (select id from public.deliveries where order_id='63000000-0000-0000-0000-000000000003'),
       jsonb_build_array(jsonb_build_object(
         'delivery_line_id', (select id from public.delivery_lines
           where delivery_id=(select id from public.deliveries where order_id='63000000-0000-0000-0000-000000000003')
             and color='White' and size='L' limit 1),
         'quantity', 5, 'reason', 'مرتجع أبيض', 'disposition', 'stock')),
       current_date, 'مرتجع أبيض', 'ret_variant_white') $q$,
  'White/L stock return is recorded separately');

select lives_ok(
  $q$ select public.rpc_create_delivery_lines(
       '63000000-0000-0000-0000-000000000003',
       '[{"colour":"Navy","size":"M","quantity":5}]'::jsonb,
       current_date, 'إعادة تسليم الكحلي', 'ret_variant_redlv_3') $q$,
  'Navy/M can be redelivered from its own stock return');

select throws_like(
  $q$ select public.rpc_void_customer_return(
       (select id from public.customer_returns
         where order_id='63000000-0000-0000-0000-000000000003'
           and status='active'
           and idempotency_key='ret_variant_navy'),
       'محاولة عكس مرتجع الكحلي بعد إعادة التسليم', 'ret_variant_void_navy') $q$,
  'P0001', 'cannot void this return because its uncredited stock allowance for Navy/M has been used by a later delivery',
  'an unused return for another variant cannot authorize voiding this consumed Navy/M return');

select lives_ok(
  $q$ select public.rpc_void_customer_return(
       (select id from public.customer_returns
         where order_id='63000000-0000-0000-0000-000000000003'
           and status='active'
           and idempotency_key='ret_variant_white'),
       'عكس مرتجع الأبيض غير المستخدم', 'ret_variant_void_white') $q$,
  'the unused White/L stock return can still be voided independently');

select n, label, detail from tap.results where not ok;
select * from finish();
rollback;
