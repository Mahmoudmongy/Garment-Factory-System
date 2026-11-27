-- 029 — استلام القص نفسه مش «شغل» بيقفل التعديل.
--
-- الفرق بين ده و028: هناك الشنط عليها شغل مراحل تانية (خياطة مثلًا)، فالتعديل
-- مقفول فعلًا. هنا القصّار هو الوحيد اللي استلم — وهو اللي بنصحّح شغله.
--
-- ليه ده اختبار مستقل: في 028 الأعداد مصحّحة والشنط مشغولة، فالـview بيرجّع
-- has_work = true لأسباب صحية. لكن ده بيخفي الحالة العادية: قص عادي، حساب
-- القصّار مربوط بكارت موظف، فاستلام القص بيتسجل تلقائيًا. لو الشاشة حسبت
-- الاستلام ده «شغل»، الزرار يختفي من أول لحظة والتعديل يبقى غير قابل للوصول
-- من الواجهة — بالظبط الحالة اللي المستخدم طلبها.
--
-- القاعدة: الشاشة والـRPC بيستخدموا نفس الشرط (wa.stage_code <> 'cut').
begin;
select plan(4);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.customers (id, code, name, created_by)
values ('ee000000-0000-0000-0000-000000000001', 'CUS9201', 'عميل القص العادي',
        '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.employees (id, code, full_name, craft_stages)
values ('ee000000-0000-0000-0000-000000000002', 'EMP9201', 'قصاص', '{cut}')
on conflict (code) do nothing;

update public.profiles
   set employee_id = 'ee000000-0000-0000-0000-000000000002'
 where id = '11111111-1111-1111-1111-111111111111';

insert into public.production_orders (id, code, customer_id, model, quantity,
                                      unit_price, order_date, status, created_by)
values ('ee000000-0000-0000-0000-000000000003', 'PO9201',
        'ee000000-0000-0000-0000-000000000001', 'قميص', 100, 10, current_date,
        'open', '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate, depends_on)
values ('ee000000-0000-0000-0000-000000000003', 'cut', 'القص', 1, 1.5, '{}')
on conflict do nothing;

select public.rpc_execute_cutting(
  'ee000000-0000-0000-0000-000000000003',
  '[{"quantity":40,"size":"M"}]'::jsonb,
  current_date, 'k9201', 40);

-- القص اتسجل باسم القصّار فعلًا — ده اللي كان بيقلب has_work.
select is(
  (select count(*)
     from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.stage_code = 'cut'),
  1::bigint,
  'استلام القص اتسجل تلقائيًا لأن حساب المنفّذ مربوط بكارت موظف'
);

select is(
  (select has_work from public.v_ui_cut_orders
    where order_id = 'ee000000-0000-0000-0000-000000000003'),
  false,
  'الشاشة بتقول «مفيش شغل» — استلام القص مش شغل بيمنع التعديل'
);

-- الحالة اللي المستخدم طلبها: قص عادي، والمستخدم عايز يصحّحه.
select lives_ok(
  $$select public.rpc_correct_cut_order(
      (select id from public.cut_orders
        where order_id = 'ee000000-0000-0000-0000-000000000003'),
      (select jsonb_agg(jsonb_build_object('bundle_id', b.id, 'quantity', 35))
         from public.bundles b
        where b.order_id = 'ee000000-0000-0000-0000-000000000003'
          and b.status <> 'cancelled'),
      35, 'العدد طلع 35 مش 40', 'k9202')$$,
  'التعديل بيمشي على قص عادي استلمه القصّار'
);

-- وبعد التعديل، أجر القص يبقى على العدد الجديد.
select is(
  (select wr.amount
     from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.stage_code = 'cut'),
  52.50::numeric,
  'أجر القص اتحسب تاني: 35 × 1.50'
);

select * from finish();
rollback;
