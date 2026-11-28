-- 0094 — الأمر الملغي بيخرج من أرضية الإنتاج.
--
-- المستخدم قال: «مش المفروض لما ألغي أمر الإنتاج الشغل بتاعه ما يظهرش عند
-- الصنايعية»؟ قبل الإصلاح، الشنط كانت بتفضل في تاب «متاح» وتاب «اللي في
-- إيده». السبب إن كل الاستعلامات كانت بتفلتر على حالة الشنطة وبس، ولا واحد
-- بصّ على production_orders.status.
--
-- الاختبار بيثبت الاتنين: الشغل بيختفي من الشاشتين اللي عليه شغل حيّ،
-- وبيظهر في تاب 'halted' — لأن الإخفاء الصامت معناه إن الصنايعي مش عارف
-- ليه شغله اختفى. وكمان rpc_assign_bundle بيرفض إسناد جديد من أمر ملغي؛
-- قبل كده كان بيقبل.

begin;
select plan(15);

insert into auth.users (id, email)
values ('94900000-0000-0000-0000-000000000001', 'w041@factory.internal')
on conflict (id) do nothing;

insert into public.employees (id, code, full_name, employment_type, status, craft_stages)
values ('94900000-0000-0000-0000-0000000000e1', 'T041_EMP', 'صنايعي 041', 'piece', 'active',
        array['collar'])
on conflict (code) do nothing;

insert into public.profiles (id, username, display_name, employee_id, is_active)
values ('94900000-0000-0000-0000-000000000001', 'w041', 'صنايعي 041',
        '94900000-0000-0000-0000-0000000000e1', true)
on conflict (id) do update set employee_id = excluded.employee_id, is_active = true;

insert into public.customers (id, code, name)
values ('94900000-0000-0000-0000-0000000000c1', 'T041_CUS', 'عميل 041')
on conflict (code) do nothing;

-- ---------------------------------------------------------------------------
-- أمر مفتوح، شنطة، مرحلة واحدة (collar)، وسند مفتوح على الصنايعي.
-- ---------------------------------------------------------------------------
insert into public.production_orders
  (id, code, customer_id, model, quantity, order_date, due_date, unit_price, status)
values ('94900000-0000-0000-0000-0000000000a1', 'T041_PO',
        '94900000-0000-0000-0000-0000000000c1', 'موديل 041', 10,
        current_date, current_date + 30, 20, 'open');

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values ('94900000-0000-0000-0000-0000000000a1', 'collar', 'الكول', 1, 3);

insert into public.bundles (id, order_id, op_code, quantity, status)
values ('94900000-0000-0000-0000-0000000000b1', '94900000-0000-0000-0000-0000000000a1',
        'T041_B1', 10, 'in_progress');

insert into public.work_assignments
  (id, bundle_id, stage_code, employee_id, quantity, rate, status)
values ('94900000-0000-0000-0000-0000000000d1', '94900000-0000-0000-0000-0000000000b1',
        'collar', '94900000-0000-0000-0000-0000000000e1', 10, 3, 'submitted');

-- ---------------------------------------------------------------------------
-- 1-2. قبل الإلغاء: الشغل ظاهر. ده خط الأساس — من غيره الاختبار ممكن يعدّي
--      لأن الشغل مش موجود أصلًا.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"94900000-0000-0000-0000-000000000001","role":"authenticated"}', true);

select is(
  jsonb_array_length((public.rpc_my_work()) -> 'holding'),
  1, 'قبل الإلغاء: الشغل ظاهر في «اللي في إيده»');

select is(
  (select count(*)::int from public.v_ui_bundle_queue
    where order_id = '94900000-0000-0000-0000-0000000000a1'),
  1, 'قبل الإلغاء: الطابور فيه سطر للمرحلة');

-- ---------------------------------------------------------------------------
-- الإلغاء نفسه. الشغل 'submitted' (مسلّم ومستني اعتماد) مش 'open'، فالحارس
-- القديم كان بيسمح بالإلغاء ويسيبه معلّق. دلوقتي بيترفض: اعتمد الشغل الأول.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', true);

select throws_ok(
  $$ select public.rpc_cancel_production_order(
       '94900000-0000-0000-0000-0000000000a1', 'سبب إلغاء للتجربة') $$,
  null, null, 'الإلغاء بيترفض طول ما فيه شغل مسلّم مستني مراجعة');

select is(
  (select status from public.production_orders
    where id = '94900000-0000-0000-0000-0000000000a1'),
  'open', 'الأمر فضل مفتوح بعد محاولة الإلغاء المرفوضة');

select set_config('request.jwt.claims',
  '{"sub":"94900000-0000-0000-0000-000000000001","role":"authenticated"}', true);

select is(
  jsonb_array_length((public.rpc_my_work()) -> 'holding'),
  1, 'الصنايعي لسه شايف شغله — الإلغاء المرفوض ما غيّرش حاجة');

-- بعد ما الشغل يتسوّى (زي ما بيحصل في الشاشة: استلام بالاعتماد)، الإلغاء بيمشي.
/* الشغل المسلّم بيفضل زي ما هو: بنلغي الأمر بـUPDATE مباشر عشان نختبر
   الحالة اللي اتعملت قبل الحارس — أمر ملغي وفيه شغل معلّق. */
update public.production_orders
   set status = 'cancelled', closed_at = now()
 where id = '94900000-0000-0000-0000-0000000000a1';

/* الصنايعي ما يقدرش يستلم شغل جديد من أمر ملغي حتى لو ضرب الـRPC مباشرة —
   الفلتر في v_ui_bundle_queue هو اللي بيوقفه، مش الشاشة. */
select set_config('request.jwt.claims',
  '{"sub":"94900000-0000-0000-0000-000000000001","role":"authenticated"}', true);

select throws_ok(
  $$ select public.rpc_claim_work('94900000-0000-0000-0000-0000000000b1', 'front') $$,
  null, null, 'مفيش استلام شغل من أمر ملغي — الحارس في القاعدة');

select is(
  (select count(*) from public.work_assignments where status = 'open'),
  0::bigint, 'ما اتخلقش أي تعيين مفتوح على أمر ملغي');

-- ---------------------------------------------------------------------------
-- 3-6. بعد الإلغاء: مفيش شغل حيّ في أي مكان.
-- ---------------------------------------------------------------------------
select is(
  jsonb_array_length((public.rpc_my_work()) -> 'holding'),
  0, 'بعد الإلغاء: «اللي في إيده» بقى فاضي');

select is(
  jsonb_array_length((public.rpc_my_work()) -> 'available'),
  0, 'بعد الإلغاء: مفيش شغل متاح من الأمر ده');

select is(
  jsonb_array_length((public.rpc_my_work()) -> 'pending'),
  0, 'بعد الإلغاء: مفيش شغل مستني اعتماد');

select is(
  (select count(*)::int from public.v_ui_bundle_queue
    where order_id = '94900000-0000-0000-0000-0000000000a1'),
  0, 'بعد الإلغاء: الطابور ما بقاش فيه سطر للأمر');

-- ---------------------------------------------------------------------------
-- 7. بس الشغل ما اختفاش بصمت: بيتعرض في تاب 'halted' عشان الصنايعي يعرف
--    إن الأمر اتلغى وهو لسه ماسك شغل منه.
-- ---------------------------------------------------------------------------
select is(
  jsonb_array_length((public.rpc_my_work()) -> 'halted'),
  1, 'الشغل المتوقف ظاهر في تاب «halted» مش اتشال بصمت');

select is(
  (public.rpc_my_work()) -> 'halted' -> 0 ->> 'order_status',
  'cancelled', 'تاب «halted» بيقول إن السبب إلغاء');

-- ---------------------------------------------------------------------------
-- 8. الإسناد من أمر ملغي بيترفض في القاعدة، مش في الشاشة.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', true);

select throws_ok(
  $$ select public.rpc_assign_bundle('T041_B1', 'collar',
       '94900000-0000-0000-0000-0000000000e1') $$,
  null, null, 'الإسناد من أمر ملغي بيترفض');

-- ---------------------------------------------------------------------------
-- 9. والأمر المقفول نفس الحكاية — «خلص» مش «مفتوح».
-- ---------------------------------------------------------------------------
update public.production_orders
   set status = 'completed', closed_at = now()
 where id = '94900000-0000-0000-0000-0000000000a1';

select is(
  (select count(*)::int from public.v_ui_bundle_queue
    where order_id = '94900000-0000-0000-0000-0000000000a1'),
  0, 'الأمر المقفول كمان ما بيدخلش الطابور');

select * from finish();
rollback;
