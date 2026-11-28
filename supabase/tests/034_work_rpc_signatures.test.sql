-- 0088 — كل دالة بتاعة الشغل بتتنادى بتوقيع واحد
--
-- حاجتين كسرتا الدورة قبل كده، والاتنين ما كانش فيه اختبار بيمسكهم:
--
--   1. rpc_assign_bundle بقى له نسختين (٤ معاملات من 0012 و٣ من 0082).
--      النداء بـ٣ معاملات بيرجع «is not unique»، يعني تسليم الشنطة من شاشة
--      رئيس العمال ومن شاشة الأمر الاتنين بيقفوا. مفيش رسالة واضحة،
--      والمستخدم بيفتكر إنه مالكش صلاحية.
--   2. الصنايعي بيسلّم من شاشته بـrpc_submit_work. لو أي طبقة حوّلتها
--      لـrpc_receive_work، بيرجع E_FORBIDDEN لأن الاعتماد بيتطلب
--      production.receive اللي الصنايعي مش عنده.
--
-- الاختبار بيحرس التوقيع نفسه، مش السلوك بس: أي هجرة جاية تضيف نسخة تانية
-- بتفشل هنا قبل ما توصل للمستخدم.

begin;
select plan(6);

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values ('e8900000-0000-0000-0000-0000000000c1', 'TSTO_C1', 'عميل توقيع');

insert into public.production_orders (id, code, customer_id, model, quantity, order_date, status)
values ('e8900000-0000-0000-0000-000000000091', 'TSTO_O1',
        'e8900000-0000-0000-0000-0000000000c1', 'موديل توقيع', 40, current_date, 'open');

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values ('e8900000-0000-0000-0000-000000000091', 'sew', 'خياطة', 1, 4);

insert into public.bundles (id, order_id, op_code, size, quantity, status)
values ('e8900000-0000-0000-0000-0000000000b1', 'e8900000-0000-0000-0000-000000000091',
        'TSTO_B1', 'm', 40, 'open');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values ('e8900000-0000-0000-0000-000000000001', 'TSTO_W1',
        'صنايعي توقيع', 'خياط', 'active', current_date - 30);

-- الصنايعي: بروفايل بدور worker بس. أي دور تاني (زي foreman) بيجيب
-- production.receive وبيخلي اختبار الصلاحية بيعدّي غلط.
insert into auth.users (id, email)
values ('e8900000-0000-0000-0000-0000000000f1', 'tsto_worker@local')
on conflict (id) do nothing;
insert into public.profiles (id, username, display_name, employee_id)
values ('e8900000-0000-0000-0000-0000000000f1', 'tst_sig_worker', 'صنايعي توقيع',
        'e8900000-0000-0000-0000-000000000001')
on conflict (id) do update set employee_id = excluded.employee_id;

delete from public.user_roles where profile_id = 'e8900000-0000-0000-0000-0000000000f1';
insert into public.user_roles (profile_id, role_id)
select 'e8900000-0000-0000-0000-0000000000f1', r.id
from public.roles r where r.code = 'worker';

-- ---------------------------------------------------------------- 1. توقيع واحد
select is(
  (select count(*)::int from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'rpc_assign_bundle'),
  1,
  'rpc_assign_bundle له نسخة واحدة بس — نسختين بتخلي النداء ملتبس'
);

-- النداء بالشكل اللي الواجهة بتبعته (٣ معاملات) لازم يشتغل. لو رجع
-- «is not unique» ده اللي المستخدم شافه.
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select lives_ok(
  $$ select public.rpc_assign_bundle('TSTO_B1', 'sew', 'e8900000-0000-0000-0000-000000000001') $$,
  'rpc_assign_bundle بتتنادى بـ٣ معاملات من غير التباس'
);

select is(
  (select status from public.work_assignments
    where bundle_id = 'e8900000-0000-0000-0000-0000000000b1' and stage_code = 'sew'),
  'open',
  'التعيين اتعمل فعلًا وحالته open'
);

-- ---------------------------------------------------------------- 2. الصنايعي بيسلّم
set local request.jwt.claims = '{"sub":"e8900000-0000-0000-0000-0000000000f1","role":"authenticated"}';

select ok(
  public.has_permission('production.self_submit'),
  'الصنايعي عنده production.self_submit'
);

select isnt(
  public.has_permission('production.receive'),
  true,
  'الصنايعي معندوش production.receive — ده اللي بيفرّق التسليم عن الاعتماد'
);

select lives_ok(
  $$ select public.rpc_submit_work(
       (select id from public.work_assignments
         where bundle_id = 'e8900000-0000-0000-0000-0000000000b1' and stage_code = 'sew'),
       40, 0, 0) $$,
  'الصنايعي بيسلّم شغله بـrpc_submit_work من غير E_FORBIDDEN'
);

select * from finish();
rollback;
