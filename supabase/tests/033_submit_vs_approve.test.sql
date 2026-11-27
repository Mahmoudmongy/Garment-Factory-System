-- 0080–0083 — التسليم مش هو الاعتماد
--
-- الملف ده بيحرس أهم فرق في دورة الأجر: الشغل اللي الصنايعي سلّمه مش فلوس
-- لحد ما رئيس الصنايعية يعتمده. قبل التعديل ده كانوا خطوة واحدة، فأول ما
-- الصنايعي يدوس «تسليم» كان الأجر بيتحسب — يعني فلوس بتستحق على شغل محدش
-- بصّ عليه.
--
-- الاختبارات بتغطي الحدود اللي بتوجع في الواقع:
--   1. التسليم مايدفعش أجر ومايخلّصش الشغل.
--   2. الاعتماد بيدفع مرة واحدة بس، ومش مرتين.
--   3. الصنايعي مايعتمدش شغله.
--   4. الشغل المستني اعتماد مش بيتعيّن لصنايعي تاني.
--   5. الرفض بيرجّع الشغل من غير أثر مالي.

begin;
select plan(29);

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values ('e8800000-0000-0000-0000-0000000000c1', 'TSTS_C1', 'عميل اختبار التسليم');

insert into public.production_orders (id, code, customer_id, model, quantity, order_date, status)
values ('e8800000-0000-0000-0000-000000000091', 'TSTS_O1',
        'e8800000-0000-0000-0000-0000000000c1', 'موديل تسليم', 100, current_date, 'open');

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values ('e8800000-0000-0000-0000-000000000091', 'sew', 'خياطة', 1, 5);

insert into public.bundles (id, order_id, op_code, size, quantity, status)
values ('e8800000-0000-0000-0000-0000000000b1', 'e8800000-0000-0000-0000-000000000091',
        'TSTS_B1', 'm', 100, 'in_progress');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values ('e8800000-0000-0000-0000-000000000001', 'TSTS_W1',
        'صنايعي تسليم اختبار', 'خياط', 'active', current_date - 30);

insert into public.work_assignments (id, bundle_id, employee_id, stage_code, quantity, rate)
values ('e8800000-0000-0000-0000-0000000000a1', 'e8800000-0000-0000-0000-0000000000b1',
        'e8800000-0000-0000-0000-000000000001', 'sew', 100, 5);

-- حساب الصنايعي: بروفايل مربوط بكرت الموظف، بدور صنايعي.
insert into auth.users (id, email)
values ('88888888-8888-8888-8888-888888888888', 'tsts_worker@local')
on conflict (id) do nothing;
insert into public.profiles (id, username, display_name, employee_id)
values ('88888888-8888-8888-8888-888888888888', 'tsts_worker', 'صنايعي', 'e8800000-0000-0000-0000-000000000001')
on conflict (id) do update set employee_id = excluded.employee_id;
delete from public.user_roles where profile_id = '88888888-8888-8888-8888-888888888888';
insert into public.user_roles (profile_id, role_id)
select '88888888-8888-8888-8888-888888888888', r.id
  from public.roles r where r.code = 'worker';

-- حساب رئيس الصنايعية: عنده production.receive.
insert into auth.users (id, email)
values ('99999999-9999-9999-9999-999999999999', 'tsts_foreman@local')
on conflict (id) do nothing;
insert into public.profiles (id, username, display_name)
values ('99999999-9999-9999-9999-999999999999', 'tsts_foreman', 'رئيس صنايعية')
on conflict (id) do nothing;
delete from public.user_roles where profile_id = '99999999-9999-9999-9999-999999999999';
insert into public.user_roles (profile_id, role_id)
select '99999999-9999-9999-9999-999999999999', r.id
  from public.roles r where r.code = 'foreman';

-- ---------------------------------------------------------------------------
-- 1. الصنايعي بيسلّم: الشغل بيتسجل، لكن الأجر لسه صفر.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '88888888-8888-8888-8888-888888888888', true);
set local role authenticated;

select lives_ok(
  $$select public.rpc_submit_work('e8800000-0000-0000-0000-0000000000a1'::uuid, 100, 0, 0)$$,
  'الصنايعي بيسلّم شغله');

reset role;

select is(
  (select status from public.work_assignments where id = 'e8800000-0000-0000-0000-0000000000a1'),
  'submitted',
  'الاستحقاق بقى submitted — لا open ولا received');

select is(
  (select count(*)::integer from public.work_receipts
    where assignment_id = 'e8800000-0000-0000-0000-0000000000a1'),
  0,
  'التسليم ما بيكتبش إيصال — الأجر ما اتحسبش');

select is(
  public.fn_worker_due('e8800000-0000-0000-0000-000000000001'), 0.00::numeric,
  'مستحق الصنايعي لسه صفر بعد التسليم');

select is(
  (select submitted_qty from public.work_submissions
    where assignment_id = 'e8800000-0000-0000-0000-0000000000a1'),
  100,
  'التسليم مسجّل بالعدد اللي الصنايعي قاله');

-- ---------------------------------------------------------------------------
-- 2. الشغل المستني اعتماد مش بيتعيّن لصنايعي تاني.
--    ده أخطر عطل: إيصالين على نفس القطعة.
-- ---------------------------------------------------------------------------
select is(
  (select assigned from public.v_ui_bundles where id = 'e8800000-0000-0000-0000-0000000000b1'),
  true,
  'الشنطة لسه محسوبة «مع صنايعي» وهي مستنية اعتماد');

select is(
  (select open_assignment from public.v_ui_bundle_queue
    where bundle_id = 'e8800000-0000-0000-0000-0000000000b1' and stage_code = 'sew'),
  true,
  'طابور رئيس الصنايعية لسه شايفها مع صنايعي — مش حرة');

select isnt(
  (select submission_id from public.v_ui_bundle_queue
    where bundle_id = 'e8800000-0000-0000-0000-0000000000b1' and stage_code = 'sew'),
  null,
  'الطابور بيعرف إن فيه تسليم مستني مراجعة');

select is(
  (select stage_done from public.v_ui_bundle_queue
    where bundle_id = 'e8800000-0000-0000-0000-0000000000b1' and stage_code = 'sew'),
  false,
  'المرحلة ما خلصتش — التسليم مش اعتماد');

-- ---------------------------------------------------------------------------
-- 3. الصنايعي مايعتمدش شغله، ومايسلّمهوش مرتين.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '88888888-8888-8888-8888-888888888888', true);
set local role authenticated;

select throws_ok(
  $$select public.rpc_receive_work('e8800000-0000-0000-0000-0000000000a1'::uuid, 100, 0, 0)$$,
  'P0001', 'you cannot approve your own work — submit it with rpc_submit_work',
  'الصنايعي ما يقدرش يعتمد شغله بنفسه');

select throws_ok(
  $$select public.rpc_submit_work('e8800000-0000-0000-0000-0000000000a1'::uuid, 100, 0, 0)$$,
  'P0001', 'you already submitted this — waiting for approval',
  'التسليم التاني لنفس الاستحقاق مرفوض');

-- ---------------------------------------------------------------------------
-- 4. رئيس الصنايعية بيعتمد: الأجر بيتحسب مرة واحدة، والتسليم بيتحوّل لإيصال.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"99999999-9999-9999-9999-999999999999","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '99999999-9999-9999-9999-999999999999', true);
set local role authenticated;

select lives_ok(
  $$select public.rpc_receive_work('e8800000-0000-0000-0000-0000000000a1'::uuid, 96, 4, 0,
      current_date, '[{"reason_code":"other","qty":4}]'::jsonb)$$,
  'رئيس الصنايعية بيعتمد بكمية أقل من اللي اتسلّمت');

reset role;

select is(
  (select accepted from public.work_receipts
    where assignment_id = 'e8800000-0000-0000-0000-0000000000a1'),
  96,
  'الإيصال مسجّل بالعدد اللي رئيس الصنايعية قبله، مش اللي الصنايعي قاله');

select is(
  public.fn_worker_due('e8800000-0000-0000-0000-000000000001'), 480.00::numeric,
  'المستحق = 96 × 5 بعد الاعتماد');

select is(
  (select count(*)::integer from public.work_submissions
    where assignment_id = 'e8800000-0000-0000-0000-0000000000a1'),
  0,
  'التسليم اتشال بعد ما اتحوّل لإيصال');

select is(
  (select status from public.work_assignments where id = 'e8800000-0000-0000-0000-0000000000a1'),
  'received',
  'الاستحقاق بقى received');

-- الاعتماد التاني مرفوض — ده اللي بيمنع دفع الأجر مرتين.
select set_config('request.jwt.claims',
  '{"sub":"99999999-9999-9999-9999-999999999999","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '99999999-9999-9999-9999-999999999999', true);
set local role authenticated;

select throws_ok(
  $$select public.rpc_receive_work('e8800000-0000-0000-0000-0000000000a1'::uuid, 96, 4, 0)$$,
  'P0001', 'this assignment was already approved',
  'الاعتماد التاني مرفوض — الأجر ما بيتدفعش مرتين');

-- ---------------------------------------------------------------------------
-- 5. الاعتماد التاني ما زادش إيصالات.
-- ---------------------------------------------------------------------------
select is(
  (select count(*)::integer from public.work_receipts
    where assignment_id = 'e8800000-0000-0000-0000-0000000000a1'),
  1,
  'الاعتماد التاني ما زادش إيصالات — إيصال واحد بس');

-- ---------------------------------------------------------------------------
-- 6. الرفض على شغل لسه ما اتعتمدش: بيرجع للصنايعي، ومن غير أثر مالي.
--    ده المسار اللي بيستخدمه رئيس الصنايعية لما يلاقي الشغل ناقص.
-- ---------------------------------------------------------------------------
reset role;
insert into public.work_assignments (id, bundle_id, employee_id, stage_code, quantity, rate)
values ('e8800000-0000-0000-0000-0000000000a2', 'e8800000-0000-0000-0000-0000000000b1',
        'e8800000-0000-0000-0000-000000000001', 'sew', 50, 5);

select set_config('request.jwt.claims',
  '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '88888888-8888-8888-8888-888888888888', true);
set local role authenticated;

select lives_ok(
  $$select public.rpc_submit_work('e8800000-0000-0000-0000-0000000000a2'::uuid, 50, 0, 0)$$,
  'تسليم تاني لشنطة تانية');

-- رفض بدون سبب مرفوض — السبب هو اللي بيقول للصنايعي يعمل إيه.
select set_config('request.jwt.claims',
  '{"sub":"99999999-9999-9999-9999-999999999999","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '99999999-9999-9999-9999-999999999999', true);
set local role authenticated;

select throws_ok(
  $$select public.rpc_reject_submission('e8800000-0000-0000-0000-0000000000a2'::uuid, '  ')$$,
  'P0001', 'a reason is required to send work back',
  'الرفض بدون سبب مرفوض');

select lives_ok(
  $$select public.rpc_reject_submission('e8800000-0000-0000-0000-0000000000a2'::uuid, 'العدد ناقص')$$,
  'الرفض بسبب بيعدّي');

reset role;

select is(
  (select status from public.work_assignments where id = 'e8800000-0000-0000-0000-0000000000a2'),
  'open',
  'الشغل رجع للصنايعي — الحالة open');

select is(
  (select count(*)::integer from public.work_submissions
    where assignment_id = 'e8800000-0000-0000-0000-0000000000a2'),
  0,
  'التسليم المرفوض اتشال من الطابور');

select is(
  public.fn_worker_due('e8800000-0000-0000-0000-000000000001'), 480.00::numeric,
  'الرفض ما غيّرش المستحق — لسه 480 من الاعتماد الأول بس');

-- ---------------------------------------------------------------------------
-- 6ب. السبب لازم يوصل للصنايعي، مش يتكتب في السجل وبس.
--     rpc_reject_submission بيمسح التسليم، فلو السبب اتخزن عليه كان ضاع.
--     التخزين على التعيين + عرضه في rpc_my_work هو اللي بيخلي الشغل المرجّع
--     مفهوم بدل ما يرجع صامت.
-- ---------------------------------------------------------------------------
select is(
  (select reject_reason from public.work_assignments
    where id = 'e8800000-0000-0000-0000-0000000000a2'),
  'العدد ناقص',
  'سبب الرفض محفوظ على التعيين');

select set_config('request.jwt.claims',
  '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '88888888-8888-8888-8888-888888888888', true);
set local role authenticated;

select is(
  (select h ->> 'reject_reason'
     from jsonb_array_elements(public.rpc_my_work() -> 'holding') h
    where h ->> 'assignment_id' = 'e8800000-0000-0000-0000-0000000000a2'),
  'العدد ناقص',
  'الصنايعي بيشوف سبب الرفض في شغله اللي في إيده');

reset role;


-- ---------------------------------------------------------------------------
-- 7. المحاسب بيشوف التسليمات.
--    تاب «تم تسليمه» في شاشة الصرف بيقرا نفس الجدول، والشاشة بتتفتح
--    بـworker.payment.create. سياسة القراءة كانت production.receive بس،
--    فالتاب كان بيطلع فاضي للمحاسب — بصمت، وده اللي بيمنع اكتشافه.
-- ---------------------------------------------------------------------------
reset role;
/* اللي في a2 رجع 'open' بالرفض، فالصنايعي بيسلّمه تاني بعد التصحيح —
   وده نفس السيناريو اللي الرفض موجود عشانه. */
select set_config('request.jwt.claims',
  '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '88888888-8888-8888-8888-888888888888', true);
set local role authenticated;
select public.rpc_submit_work('e8800000-0000-0000-0000-0000000000a2'::uuid, 50, 0, 0);
reset role;

/* إعادة التسليم بتمسح السبب: المشكلة اتحلت، فالشغل ما يفضلش معلّم كمرجّع. */
select is(
  (select reject_reason from public.work_assignments
    where id = 'e8800000-0000-0000-0000-0000000000a2'),
  null,
  'إعادة التسليم بتصفّر سبب الرفض');

insert into auth.users (id, email)
values ('bbbb0000-0000-0000-0000-0000000000aa', 'tsts_acc@local')
on conflict (id) do nothing;
insert into public.profiles (id, username, display_name)
values ('bbbb0000-0000-0000-0000-0000000000aa', 'tsts_acc', 'محاسب')
on conflict (id) do nothing;
delete from public.user_roles where profile_id = 'bbbb0000-0000-0000-0000-0000000000aa';
insert into public.user_roles (profile_id, role_id)
select 'bbbb0000-0000-0000-0000-0000000000aa', r.id
  from public.roles r where r.code = 'accountant';

select set_config('request.jwt.claims',
  '{"sub":"bbbb0000-0000-0000-0000-0000000000aa","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  'bbbb0000-0000-0000-0000-0000000000aa', true);
set local role authenticated;

select is(
  (select count(*)::integer from public.v_ui_work_submissions
    where assignment_id = 'e8800000-0000-0000-0000-0000000000a2'),
  1,
  'المحاسب بيشوف التسليم في تاب شاشة الصرف');

/* القراءة مش قرار: المحاسب ما يعتمدش. لو الصلاحية دي اتوسّعت غلط، أي حد
   يقدر يقرا التسليمات يقدر يدفع أجر عليها. */
select throws_ok(
  $$select public.rpc_receive_work('e8800000-0000-0000-0000-0000000000a2'::uuid, 50, 0, 0)$$,
  'P0001', 'missing permission production.receive',
  'المحاسب ما يعتمدش الشغل — القراءة مش قرار');

select * from finish();
rollback;
