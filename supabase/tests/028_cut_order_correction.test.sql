-- 028 — تعديل أمر القص بعد التنفيذ، والحد اللي بيقف عنده.
--
-- الطلب: «طالما لسه ما فيش صنايعة استلموا حاجة أقدر أعدّل في أمر القص».
-- القاعدة دي بالظبط هي اللي الملف ده بيحرسها:
--
--   • أمر القص بقى مستند. القص بيطلّع مستند بكود، والشنط بتتلزق فيه. قبل
--     كده مكنش فيه حاجة اسمها «أمر قص» — كان فيه شنط متفرقة ومجموع محسوب.
--   • التعديل بيمس المستند كوحدة: تعديل عدد شنطة، إضافة شنطة، شيل شنطة،
--     وتغيير العدد المعلن — كله في معاملة واحدة.
--   • أول ما صنايعي يستلم شنطة على مرحلة بعد القص (يعني أجر اتحسب على عددها)،
--     التعديل بيتقفل على الشنطة دي. الأجر اتحسب على رقم، وتغيير الرقم بعده
--     بيخلق فرق مش مسجّل في أي مكان.
--   • استلام القص نفسه مش بيقفل التعديل — القص هو اللي بيتعدّل، وأجر القصّار
--     بيتحسب تاني على العدد الجديد. لو قفل بيه، التعديل يبقى مستحيل في أي
--     مصنع بيربط حساب القصّار بكارت موظف.
--
-- الأرقام: أمر بـ100 قطعة، قص 40+20=60 والقصّار قال 65 (فاقد 5)، ثم تعديل
-- بيضيف شنطة 15 فيبقى 75 والعدد المعلن 75 (فاقد صفر). بعدها استلام شغل
-- بيرفض أي تعديل.
begin;
select plan(17);

-- ---------------------------------------------------------------- fixtures
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.customers (id, code, name, created_by)
values ('ff000000-0000-0000-0000-000000000001', 'CUS9101', 'عميل اختبار القص',
        '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, quantity, unit_price, order_date, status, created_by)
values ('ff000000-0000-0000-0000-000000000002', 'PO9101',
        'ff000000-0000-0000-0000-000000000001', 'موديل قص', 100, 10,
        current_date, 'open', '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

-- مرحلة القص موجودة في الأمر وبسعر. ده اللي بيخلّي التنفيذ يسجّل استلام.
insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate, depends_on)
values ('ff000000-0000-0000-0000-000000000002', 'cut', 'القص', 1, 1.50, '{}'),
       ('ff000000-0000-0000-0000-000000000002', 'collar', 'الكول', 2, 2.50, '{cut}')
on conflict (order_id, stage_code) do nothing;

-- الحساب اللي بينفّذ مربوط بكارت موظف، وإلا مفيش استلام يتسجل.
insert into public.employees (id, code, full_name, craft_stages, created_by)
values ('ff000000-0000-0000-0000-0000000000e1', 'EMP9101', 'قصّار اختبار',
        '{cut,collar}', '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

update public.profiles
   set employee_id = 'ff000000-0000-0000-0000-0000000000e1'
 where id = '11111111-1111-1111-1111-111111111111';

-- --------------------------------------------------- القص بيطلّع مستند
select lives_ok(
  $$select public.rpc_execute_cutting(
      'ff000000-0000-0000-0000-000000000002',
      '[{"quantity":40,"size":"M","color":"أبيض","code":"CUTM9101"},
        {"quantity":20,"size":"L","color":"أبيض","code":"CUTL9101"}]'::jsonb,
      current_date, 'k-cut-1', 65)$$,
  'القص بينفّذ ويطلّع أمر قص'
);

select is(
  (select count(*)::integer from public.cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'),
  1,
  'أمر قص واحد اتسجل للأمر'
);

select is(
  (select declared_qty from public.cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'),
  65,
  'العدد المعلن من القصّار محفوظ كما هو'
);

select is(
  (select sum(quantity)::integer from public.bundles
    where order_id = 'ff000000-0000-0000-0000-000000000002'
      and status <> 'cancelled'),
  60,
  'مجموع الشنط اللي طلعت 60'
);

select is(
  (select variance_qty from public.v_ui_cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'),
  5,
  'الفاقد 5 قطع — الفرق بين المعلن والشنط'
);

select is(
  (select count(*)::integer from public.bundles
    where order_id = 'ff000000-0000-0000-0000-000000000002'
      and cut_id is null),
  0,
  'كل شنطة اتلزقت في أمر القص بتاعها'
);

-- --------------------------------- التعديل مسموح قبل ما حد يستلم
select lives_ok(
  $$select public.rpc_correct_cut_order(
      (select id from public.cut_orders
        where order_id = 'ff000000-0000-0000-0000-000000000002'),
      (select jsonb_agg(jsonb_build_object('bundle_id', id, 'quantity', quantity))
         from public.bundles
        where order_id = 'ff000000-0000-0000-0000-000000000002'
          and status <> 'cancelled')
      || '[{"quantity":15,"size":"L","color":"أبيض"}]'::jsonb,
      75, 'الورقة كانت غلط', 'k-fix-1')$$,
  'التعديل بينفّذ طالما مفيش شغل مستلم'
);

select is(
  (select sum(quantity)::integer from public.bundles
    where order_id = 'ff000000-0000-0000-0000-000000000002'
      and status <> 'cancelled'),
  75,
  'الشنط بقت 40 + 20 + 15 = 75 بعد الإضافة'
);

select is(
  (select declared_qty from public.cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'),
  75,
  'العدد المعلن اتحدّث في نفس المعاملة'
);

select is(
  (select correction_count from public.cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'),
  1,
  'المستند بيسجّل إنه اتعدّل مرة'
);

/* أجر القص لازم يمشي مع العدد. الشنطة M كانت 40، والقص بسعر 1.50 ⇒ 60.00.
   بعد ما نقلبها 25 يبقى 37.50. لو الأجر فضل 60 على 25 قطعة، القصّار اتدفع
   على شغل مش موجود. */
select public.rpc_correct_cut_order(
  (select id from public.cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'),
  (select jsonb_agg(jsonb_build_object(
            'bundle_id', b.id,
            'quantity', case when b.op_code = 'CUTM9101' then 25 else b.quantity end))
     from public.bundles b
    where b.order_id = 'ff000000-0000-0000-0000-000000000002'
      and b.status <> 'cancelled'),
  60, 'الشنطة M طلعت 25 مش 40', 'k-fix-4');

select is(
  (select wr.amount
     from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
     join public.bundles b on b.id = wa.bundle_id
    where b.op_code = 'CUTM9101' and wa.stage_code = 'cut'),
  37.50::numeric,
  'أجر القص اتحسب تاني على العدد الجديد'
);

select is(
  (select wa.quantity
     from public.work_assignments wa
     join public.bundles b on b.id = wa.bundle_id
    where b.op_code = 'CUTM9101' and wa.stage_code = 'cut'),
  25,
  'كمية تخصيص القص بقت 25'
);

-- ---------------------------- الحد: أول استلام بيقفل التعديل على الشنطة
insert into public.work_assignments (id, bundle_id, stage_code, employee_id, quantity, rate)
select 'ff000000-0000-0000-0000-0000000000a1', b.id, 'collar',
       'ff000000-0000-0000-0000-0000000000e1', b.quantity, 2.50
  from public.bundles b
 where b.op_code = 'CUTM9101';

insert into public.work_receipts (assignment_id, accepted, rejected, rework, amount, receipt_date)
values ('ff000000-0000-0000-0000-0000000000a1', 40, 0, 0, 60.00, current_date);

select throws_ok(
  $$select public.rpc_correct_cut_order(
      (select id from public.cut_orders
        where order_id = 'ff000000-0000-0000-0000-000000000002'),
      (select jsonb_agg(jsonb_build_object('bundle_id', id, 'quantity', quantity))
         from public.bundles
        where order_id = 'ff000000-0000-0000-0000-000000000002'
          and status <> 'cancelled')
      || '[{"quantity":15,"size":"L","color":"أبيض"}]'::jsonb,
      75, 'محاولة تعديل بعد الاستلام', 'k-fix-2')$$,
  'P0001',
  null,
  'بعد استلام الصنايعي التعديل بيترفض'
);

-- الشنطة اللي عليها شغل مينفعش تتشال من المستند كمان.
select throws_ok(
  $$select public.rpc_correct_cut_order(
      (select id from public.cut_orders
        where order_id = 'ff000000-0000-0000-0000-000000000002'),
      (select jsonb_agg(jsonb_build_object('bundle_id', id, 'quantity', quantity))
         from public.bundles
        where order_id = 'ff000000-0000-0000-0000-000000000002'
          and status <> 'cancelled'
          and op_code <> 'CUTM9101'),
      75, 'شيل الشنطة اللي عليها شغل', 'k-fix-3')$$,
  'P0001',
  null,
  'الشنطة اللي عليها شغل مينفعش تتشال'
);

-- ------------------------------------------- حراسات على مستوى الأمر
select throws_ok(
  $$select public.rpc_execute_cutting(
      'ff000000-0000-0000-0000-000000000002',
      '[{"quantity":50,"size":"S"}]'::jsonb,
      current_date, 'k-cut-2', 50)$$,
  'P0001',
  null,
  'قص زيادة عن كمية الأمر بيترفض'
);

select is(
  (select has_work from public.v_ui_cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'
    order by code limit 1),
  true,
  'الشاشة بتعرف إن المستند عليه شغل مستلم'
);

select is(
  (select status from public.cut_orders
    where order_id = 'ff000000-0000-0000-0000-000000000002'),
  'corrected',
  'حالة المستند بقت «معدّل»'
);

select * from finish();
rollback;
