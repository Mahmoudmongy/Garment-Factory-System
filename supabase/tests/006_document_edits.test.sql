-- تعديل المستندات بعد ترحيلها (0019).
--
-- التعديل في الواقع مش رفاهية: أمر بيتكتب 60 وبعدين يتضح 61، واستلام قماش
-- بيتسجل برقم غلط. الاختبارات دي بتثبّت الحدود: التعديل مسموح طول ما المستند
-- مفتوح، ومسموح تنزّل الكمية تحت اللي اتقص فعلاً، لكن المستند المقفول/الملغي
-- مبيتعدلش، والتعديل لازم يبان في سجل التعديلات.
begin;
select plan(14);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- fixtures
create temp table _c as
  select (public.rpc_create_customer('عميل تعديل', '01000000000', 'T') ->> 'id')::uuid as id;

create temp table _o as
  select (public.rpc_create_production_order(
    (select id from _c), 'موديل تعديل', 60, 100, null, null, null, null) ->> 'id')::uuid as id;

select public.rpc_receive_fabric((select id from _c), 'إسود', 500, null, null, null, null);

-- ---------------------------------------------------------------- raise the quantity
select is(
  (public.rpc_update_order((select id from _o), 61) ->> 'quantity')::numeric,
  61::numeric, 'the quantity can be raised');

select is(
  (select quantity from public.production_orders where id = (select id from _o)),
  61::numeric, 'the new quantity is what the row holds');

select is(
  (public.rpc_update_order((select id from _o), 240) ->> 'old_quantity')::numeric,
  61::numeric, 'the call reports what the quantity was before');

-- ---------------------------------------------------------------- other fields
select public.rpc_update_order((select id from _o), null, 135, 'موديل معدّل', null, null, 'ملاحظة');
select is(
  (select piece_price::text from public.production_orders where id = (select id from _o)),
  '135.00', 'the piece price can be corrected');
select is(
  (select model_name from public.production_orders where id = (select id from _o)),
  'موديل معدّل', 'the model name can be corrected');

-- Omitting a value leaves it alone, so a form that only sends one field is safe.
select public.rpc_update_order((select id from _o), 250);
select is(
  (select piece_price::text from public.production_orders where id = (select id from _o)),
  '135.00', 'a field left out of the call keeps its value');

-- ---------------------------------------------------------------- cut, then lower
select public.rpc_execute_cutting(
  (select id from _o), '[{"colour":"إسود","size":"L","quantity":200}]'::jsonb, 40, null, null, true);

select is(
  (select coalesce(sum(quantity), 0) from public.cut_lines)::numeric,
  200::numeric, 'the cutting was recorded');

-- The rule the operator asked for: cutting can be miscounted, so the order
-- quantity may drop below what was already cut.
select lives_ok(
  format('select public.rpc_update_order(%L, 61)', (select id from _o)),
  'the quantity may be lowered below what was already cut');

select is(
  (select quantity from public.production_orders where id = (select id from _o)),
  61::numeric, 'the lowered quantity is stored');

select is(
  (select coalesce(sum(quantity), 0) from public.cut_lines)::numeric,
  200::numeric, 'the cut lines are not touched by the order edit');

-- ---------------------------------------------------------------- guards
select throws_ok(
  format('select public.rpc_update_order(%L, 0)', (select id from _o)),
  'P0001', 'E_QTY_POSITIVE%', 'a zero quantity is refused');

select throws_ok(
  format('select public.rpc_update_order(%L, 10, -5)', (select id from _o)),
  'P0001', 'E_PRICE_NEGATIVE%', 'a negative piece price is refused');

select public.rpc_cancel_production_order((select id from _o), 'اختبار');
select throws_ok(
  format('select public.rpc_update_order(%L, 70)', (select id from _o)),
  'P0001', 'E_ORDER_NOT_OPEN%', 'a cancelled order cannot be edited');

-- ---------------------------------------------------------------- audit
select ok(
  (select count(*) from public.audit_log
    where table_name = 'production_orders' and action = 'update') >= 4,
  'every edit lands in the audit log');

-- ---------------------------------------------------------------- fabric receipt
create temp table _f as
  select id from public.customer_fabric_movements
   where customer_id = (select id from _c) and movement = 'receive' limit 1;

select lives_ok(
  format('select public.rpc_update_fabric_receipt(%L, 410, null, null, %L)',
         (select id from _f), 'تصحيح بعد الجرد'),
  'a fabric receipt can be corrected');

select is(
  (select quantity::text from public.customer_fabric_movements where id = (select id from _f)),
  '410.000', 'the corrected receipt quantity is stored');

select * from finish();
rollback;
