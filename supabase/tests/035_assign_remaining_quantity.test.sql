-- 0089 — التعيين بيسند الكمية المتبقية مش الكمية كلها
--
-- المشكلة اللي الاختبار بيحرسها: rpc_assign_bundle كان بيسند
-- v_bundle.quantity دايمًا. شنطة ١٢٠، التعريش اتسلّم ١١٨ واترفض ٢. النداء
-- اللي بعده كان بيسند ١٢٠ تاني — ٢٤٠ مسندة على شنطة ١٢٠. الشاشة بتجمع
-- الـaccepted فبتطلع ٢٣٨ قطعة لشنطة واحدة، والـ٢ المرفوضة تضيع من الشغل
-- ومحدش بيعملها.
--
-- الفحص القديم كان بيمنع التعيين المزدوج وقت ما يكون فيه تعيين مفتوح بس.
-- أول ما يتقفل، الشنطة ترجع تقبل كمية كاملة كأن المرحلة ما اتلمستش.
--
-- الاختبار بيمشي الدورة الحقيقية: تعيين كامل → استلام ١١٨ ورفض ٢ →
-- تعيين تاني لازم يكون ٢ → استلام ٢ → التعيين التالت لازم يترفض E_STAGE_DONE.

begin;
select plan(7);

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values ('e8900000-0000-0000-0000-0000000001c1', 'TSTQ_C1', 'عميل كمية');

insert into public.production_orders (id, code, customer_id, model, quantity, order_date, status)
values ('e8900000-0000-0000-0000-000000000191', 'TSTQ_O1',
        'e8900000-0000-0000-0000-0000000001c1', 'موديل كمية', 120, current_date, 'open');

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values ('e8900000-0000-0000-0000-000000000191', 'sew', 'خياطة', 1, 3);

insert into public.bundles (id, order_id, op_code, size, quantity, status)
values ('e8900000-0000-0000-0000-0000000001b1', 'e8900000-0000-0000-0000-000000000191',
        'TSTQ_B1', 'm', 120, 'open');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values ('e8900000-0000-0000-0000-000000000101', 'TSTQ_W1',
        'صنايعي كمية', 'خياط', 'active', current_date - 30);

insert into public.reject_reasons (code, name_ar)
values ('sewing', 'خياطة') on conflict (code) do nothing;

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- 1. التعيين الأول كامل
select is(
  (public.rpc_assign_bundle('TSTQ_B1', 'sew', 'e8900000-0000-0000-0000-000000000101')
     ->> 'quantity')::int,
  120,
  'التعيين الأول على مرحلة فاضية بيسند الكمية كلها'
);

-- ---------------------------------------------------------------- 2. استلام جزئي
select lives_ok(
  format($$ select public.rpc_receive_work(
             %L::uuid, 118, 2, 0, current_date,
             '[{"reason_code":"sewing","qty":2}]'::jsonb, 'tstq-r1') $$,
         (select id from public.work_assignments
           where bundle_id = 'e8900000-0000-0000-0000-0000000001b1' and stage_code = 'sew')),
  'استلام ١١٨ ورفض ٢ بيعدّي'
);

select is(
  (select accepted_qty from public.v_ui_bundle_queue
    where bundle_code = 'TSTQ_B1' and stage_code = 'sew'),
  118,
  'المقبول ١١٨ بس — المرفوض مش بيتحسب منجز'
);

-- ---------------------------------------------------------------- 3. التعيين التاني = المتبقي
select is(
  (public.rpc_assign_bundle('TSTQ_B1', 'sew', 'e8900000-0000-0000-0000-000000000101')
     ->> 'quantity')::int,
  2,
  'التعيين التاني بيسند المتبقي (٢) مش الكمية كلها (١٢٠)'
);

-- ---------------------------------------------------------------- 4. إكمال المتبقي
select lives_ok(
  format($$ select public.rpc_receive_work(
             %L::uuid, 2, 0, 0, current_date, '[]'::jsonb, 'tstq-r2') $$,
         (select id from public.work_assignments
           where bundle_id = 'e8900000-0000-0000-0000-0000000001b1' and stage_code = 'sew'
             and status = 'open')),
  'استلام الـ٢ المتبقية بيعدّي'
);

select is(
  (select stage_done from public.v_ui_bundle_queue
    where bundle_code = 'TSTQ_B1' and stage_code = 'sew'),
  true,
  'المرحلة اتقفلت بعد ما المقبول وصل ١٢٠'
);

-- ---------------------------------------------------------------- 5. مفيش شغل فاضل
select throws_ok(
  $$ select public.rpc_assign_bundle('TSTQ_B1', 'sew', 'e8900000-0000-0000-0000-000000000101') $$,
  'P0001',
  null,
  'التعيين بعد اكتمال المرحلة بيترفض E_STAGE_DONE بدل صف بكمية صفر'
);

select * from finish();
rollback;
