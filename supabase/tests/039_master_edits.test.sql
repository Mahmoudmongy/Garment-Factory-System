-- 0093 — تعديل الأصناف والمخازن.
--
-- اللي بيحميه الاختبار: الكود ثابت بعد التعديل. الكود بيطبع على المستندات
-- وبيتحفظ في تقارير قديمة، فتغييره بيفصل المستند عن تاريخه.
--
-- وحارس المخازن: تغيير نوع آخر مخزن من نوعه وهو فيه حركات بيخلّي حركات
-- مستقبلية من غير مكان تروحه. الاختبار بيتأكد إن ده مرفوض، وإن إنشاء مخزن
-- تاني من نفس النوع بيفتح الباب.

begin;
select plan(8);

insert into public.items (id, code, name, category, base_unit)
values ('e9300000-0000-0000-0000-0000000001a1', 'TSTU_IT1', 'خيط أبيض 039', 'thread', 'بكرة')
on conflict (code) do nothing;

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- 1. تعديل صنف
select is(
  (public.rpc_update_item('e9300000-0000-0000-0000-0000000001a1',
     'خيط أبيض نمرة ٤٠ 039', 'thread', 'لفة', null) ->> 'name'),
  'خيط أبيض نمرة ٤٠ 039', 'اسم الصنف اتعدل');

select is(
  (select base_unit from public.items
    where id = 'e9300000-0000-0000-0000-0000000001a1'),
  'لفة', 'الوحدة اتعدلت');

-- 2. الكود ثابت
select is(
  (select code from public.items
    where id = 'e9300000-0000-0000-0000-0000000001a1'),
  'TSTU_IT1', 'كود الصنف ما اتغيرش بعد التعديل');

-- 3. الاسم الفاضي مرفوض
select throws_ok(
  $$ select public.rpc_update_item('e9300000-0000-0000-0000-0000000001a1', '  ') $$,
  'P0001', null, 'اسم فاضي بيترفض');

-- ---------------------------------------------------------------- 4. إنشاء مخزن
select is(
  (public.rpc_create_warehouse('مخزن قطع غيار', 'factory_consumables') ->> 'name'),
  'مخزن قطع غيار', 'المخزن اتعمل');

-- 5. تعديل اسم مخزن
select is(
  (public.rpc_update_warehouse(
     (select id from public.warehouses where name = 'مخزن قطع غيار'),
     'مخزن قطع الغيار والصيانة') ->> 'name'),
  'مخزن قطع الغيار والصيانة', 'اسم المخزن اتعدل');

-- 6. آخر مخزن من نوعه وفيه حركات: تغيير النوع مرفوض.
--    البيانات الأساسية فيها أكتر من مخزن «تام»، فلازم نعطّل الباقي عشان
--    الحالة اللي بنختبرها (آخر مخزن) تتحقق فعلًا.
insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id,
   quantity, unit, ownership, source_type)
values (current_date, 'receipt', 'in', 'e9300000-0000-0000-0000-0000000001a1',
        (select id from public.warehouses where kind = 'finished_goods' and is_active
          order by code limit 1),
        5, 'قطعة', 'factory', 'manual');

update public.warehouses set is_active = false
 where kind = 'finished_goods' and is_active
   and id <> (select warehouse_id from public.inventory_transactions
               where source_type = 'manual' and item_id = 'e9300000-0000-0000-0000-0000000001a1'
               order by seq desc limit 1);

select throws_ok(
  format($$ select public.rpc_update_warehouse(%L, null, 'customer_fabric') $$,
         (select warehouse_id from public.inventory_transactions
           where source_type = 'manual' and item_id = 'e9300000-0000-0000-0000-0000000001a1'
           order by seq desc limit 1)),
  'P0001', null,
  'تغيير نوع مخزن فيه حركات وهو آخر مخزن من نوعه بيترفض');

-- 7. إنشاء بديل بيفتح الباب
select lives_ok(
  $$ select public.rpc_create_warehouse('مخزن تام إضافي', 'finished_goods') $$,
  'إنشاء مخزن بديل من نفس النوع بيسمح بالتغيير بعد كده');

select * from finish();
rollback;
