-- 0093 — تعديل أمر تشغيل قائم ومراحله.
--
-- اللي بيحميه الاختبار: الأمر بيتعدل فعلًا، والرفض بيحصل في المكان الصح.
-- الحارس الوحيد على الكمية هو التسليم — تصحيح الكمية تحت المتقص مسموح
-- بالقصد، لأن غلطة القص بتتصحح كده والشاشة بتقول للمستخدم كده.
--
-- وفيه حارس تاني أقل وضوحًا: سعر مرحلة اتقبض عليه شغل ما يتعدلش من هنا.
-- الصرف اتعمل على الرقم القديم، فتعديله هيخلّي مستند الصرف وتكلفة الأمر
-- ما يتطابقوش من غير ما حد يعرف.

begin;
select plan(11);

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values ('e9300000-0000-0000-0000-0000000000c1', 'TSTU_C1', 'عميل تعديل')
on conflict (code) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, order_date, status)
values ('e9300000-0000-0000-0000-000000000091', 'TSTU_O1',
        'e9300000-0000-0000-0000-0000000000c1', 'موديل قديم', 10, 100,
        current_date, 'open')
on conflict (code) do nothing;

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values
  ('e9300000-0000-0000-0000-000000000091', 'sew',   'خياطة',  1, 3),
  ('e9300000-0000-0000-0000-000000000091', 'iron',  'مكوة',   2, 1.5),
  ('e9300000-0000-0000-0000-000000000091', 'pack',  'تغليف',  3, 0.5)
on conflict do nothing;

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- 1. تعديل الرأس
select is(
  (public.rpc_update_order(
     'e9300000-0000-0000-0000-000000000091',
     120, 12.5, 'موديل جديد', current_date, current_date + 10, 'ملاحظة'
   ) ->> 'quantity')::int,
  120, 'الكمية اتعدلت');

select is(
  (select unit_price::numeric(14,2) from public.production_orders
    where id = 'e9300000-0000-0000-0000-000000000091'),
  12.50::numeric(14,2), 'سعر القطعة اتعدل');

select is(
  (select model from public.production_orders
    where id = 'e9300000-0000-0000-0000-000000000091'),
  'موديل جديد', 'الموديل اتعدل');

-- 2. حقل ما اتبعتش ما بيتمسحش
select is(
  (select notes from public.production_orders
    where id = 'e9300000-0000-0000-0000-000000000091'),
  'ملاحظة', 'الملاحظات اتكتبت');

select is(
  (select model from public.production_orders
    where id = 'e9300000-0000-0000-0000-000000000091'),
  'موديل جديد', 'النداء اللي بعد كده مش هيمسح الموديل');

-- ---------------------------------------------------------------- 3. تقليل الكمية تحت المتقص مسموح
insert into public.bundles (id, order_id, op_code, size, quantity, status)
values ('e9300000-0000-0000-0000-0000000000b1', 'e9300000-0000-0000-0000-000000000091',
        'TSTU_B1', 'm', 80, 'open')
on conflict do nothing;

select lives_ok(
  $$ select public.rpc_update_order('e9300000-0000-0000-0000-000000000091', 60) $$,
  'تقليل الكمية تحت المتقص مسموح — تصحيح غلطة القص');

-- ---------------------------------------------------------------- 4. تحت المسلَّم مرفوض
insert into public.deliveries (id, order_id, code, quantity, delivery_date)
values ('e9300000-0000-0000-0000-0000000000d1', 'e9300000-0000-0000-0000-000000000091',
        'TSTU_DLV1', 55, current_date)
on conflict do nothing;

select throws_ok(
  $$ select public.rpc_update_order('e9300000-0000-0000-0000-000000000091', 50) $$,
  'P0001', null,
  'الكمية ما تنزلش تحت اللي اتسلّم فعلًا');

-- ---------------------------------------------------------------- 5. تعديل المراحل
select is(
  (public.rpc_update_order_stages(
     'e9300000-0000-0000-0000-000000000091',
     '[{"stage_code":"iron","rate":2.25}]'::jsonb
   ) ->> 'updated')::int,
  1, 'مرحلة واحدة اتعدلت');

select is(
  (select rate::numeric(14,2) from public.production_order_stages
    where order_id = 'e9300000-0000-0000-0000-000000000091' and stage_code = 'iron'),
  2.25::numeric(14,2), 'سعر المكوة اتعدل');

select is(
  (select count(*)::int from public.production_order_stages
    where order_id = 'e9300000-0000-0000-0000-000000000091'),
  3, 'المراحل التانية ما اتمسحتش');

-- ---------------------------------------------------------------- 6. مرحلة مش موجودة
select throws_ok(
  $$ select public.rpc_update_order_stages(
       'e9300000-0000-0000-0000-000000000091',
       '[{"stage_code":"nope","rate":5}]'::jsonb) $$,
  'P0001', null,
  'مرحلة مش موجودة في الأمر بتترفض');

select * from finish();
rollback;
