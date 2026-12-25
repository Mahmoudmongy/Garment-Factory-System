-- 0076 — صرف الأجر يحترم أساس الأجر
--
-- البج اللي الملف ده بيحرسه: rpc_pay_worker كان بيحسب المستحق من إيصالات
-- الشغل بس. الصنايعي بالراتب الشهري مالوش إيصالات، فالمستحق = 0، وأي
-- تصريف شهري كان بيرفض بـE_OVERPAY. الاختبار ده بيثبت إن الشهري بيتصرف
-- والقطعة ما اتغيّرتش.

begin;
select plan(8);

-- ---------------------------------------------------------------- fixtures
insert into public.employees (id, code, full_name, job_title, status, start_date)
values ('e7600000-0000-0000-0000-000000000001', 'TSTB_M1',
        'صنايعي شهري اختبار', 'خياط', 'active', (date_trunc('month', current_date) - interval '3 months')::date);

insert into public.employee_pay_terms (employee_id, pay_basis, monthly_salary, effective_from)
values ('e7600000-0000-0000-0000-000000000001', 'monthly', 5000,
        (date_trunc('month', current_date) - interval '3 months')::date);

insert into public.customers (id, code, name)
values ('e7600000-0000-0000-0000-0000000000c1', 'TSTB_C1', 'عميل اختبار أساس الأجر');

insert into public.production_orders (id, code, customer_id, model, quantity, order_date, status)
values ('e7600000-0000-0000-0000-000000000091', 'TSTB_O1',
        'e7600000-0000-0000-0000-0000000000c1', 'موديل', 500, current_date, 'open');

insert into public.bundles (id, order_id, op_code, size, quantity, status)
values ('e7600000-0000-0000-0000-0000000000b1', 'e7600000-0000-0000-0000-000000000091',
        'TSTB_B1', 'm', 500, 'in_progress');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values ('e7600000-0000-0000-0000-000000000002', 'TSTB_P1',
        'صنايعي قطعة اختبار', 'خياط', 'active', current_date - 90);

insert into public.work_assignments (id, bundle_id, employee_id, stage_code, quantity, rate)
values ('e7600000-0000-0000-0000-0000000000a1', 'e7600000-0000-0000-0000-0000000000b1',
        'e7600000-0000-0000-0000-000000000002', 'sew', 100, 5);

insert into public.work_receipts (assignment_id, accepted, rejected, amount, receipt_date)
values ('e7600000-0000-0000-0000-0000000000a1', 100, 0, 500, current_date);

insert into auth.users (id, email)
values ('76767676-7676-7676-7676-767676767676', 'tst_basis@local')
on conflict (id) do nothing;
insert into public.profiles (id, username, display_name)
values ('76767676-7676-7676-7676-767676767676', 'tst_basis', 'محاسب')
on conflict (id) do nothing;
delete from public.user_roles where profile_id = '76767676-7676-7676-7676-767676767676';
insert into public.user_roles (profile_id, role_id)
select '76767676-7676-7676-7676-767676767676', r.id
  from public.roles r where r.code = 'super_admin'
on conflict do nothing;

/* fn_worker_due داخلية (زي باقي fn_*) فبتتنفذ هنا كـservice_role. الـRPCs
   اللي الشاشة بتناديها بتتنفذ كـauthenticated لأن ده اللي بيحدد الصلاحيات. */
select set_config('request.jwt.claims',
  '{"sub":"76767676-7676-7676-7676-767676767676","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '76767676-7676-7676-7676-767676767676', true);
set local role service_role;

-- ---------------------------------------------------------------------------
-- 1. صنايعي بالراتب الشهري: مالوش إيصالات، وبرضه ليه مستحق.
-- ---------------------------------------------------------------------------
select ok(
  public.fn_worker_due('e7600000-0000-0000-0000-000000000001') > 0,
  'الصنايعي الشهري ليه مستحق رغم إنه مالوش إيصالات');

/* الأجر الثابت أصبح يُحتسب بالنسب: 3 شهور كاملة + الجزء المنقضي من الشهر
   الحالي. الصيغة صريحة حتى لا يعتمد الاختبار على يوم تشغيله. */
select is(
  public.fn_worker_due('e7600000-0000-0000-0000-000000000001'),
  public.fn_money(15000 + 5000 * extract(day from current_date)::numeric
    / extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day'))),
  'المستحق = 3 شهور كاملة + الجزء المنقضي من الشهر الحالي');

create temp table t032_state as
  select public.fn_worker_due('e7600000-0000-0000-0000-000000000001') as due_before;
grant select on t032_state to authenticated, service_role;

set local role authenticated;
select lives_ok(
  format($$select public.rpc_post_monthly_salaries(%L::date, null, 'tstb-key-1')$$,
    (date_trunc('month', current_date) - interval '1 month')::date),
  'التصريف الشهري بيعدّي للصنايعي بالراتب');

set local role service_role;
select is(
  public.fn_worker_due('e7600000-0000-0000-0000-000000000001'),
  (select due_before from t032_state) - 5000::numeric,
  'المستحق قلّ بمقدار مرتب الشهر اللي اتصرف');

-- ---------------------------------------------------------------------------
-- 2. صنايعي بالقطعة: نفس السلوك القديم، عشان الإصلاح ما يفتحش باب الدفع الزايد.
-- ---------------------------------------------------------------------------
select is(
  public.fn_worker_due('e7600000-0000-0000-0000-000000000002'), 500.00::numeric,
  'الصنايعي بالقطعة مستحقه من إيصالاته');

set local role authenticated;
select lives_ok(
  format($$select public.rpc_pay_worker(%L::uuid, 500, %L::uuid, %L::date,
    '[]'::jsonb, 't', 'tstb-key-2')$$,
    'e7600000-0000-0000-0000-000000000002',
    (select id from public.financial_accounts where is_active order by created_at limit 1),
    current_date),
  'صرف القطعة شغال زي الأول');

set local role service_role;
select is(
  public.fn_worker_due('e7600000-0000-0000-0000-000000000002'), 0.00::numeric,
  'مستحق القطعة بقى صفر بعد الصرف');

-- ---------------------------------------------------------------------------
-- 3. الرقم اللي الشاشة بتعرضه = الرقم اللي السيرفر بيقبله.
-- v_ui_workers هو مصدر شاشة الصرف وكارت الصنايعي، وfn_worker_due هو اللي
-- rpc_pay_worker بيرفض عليه الدفع الزايد. لو اختلفوا، الشاشة بتعرض مبلغ
-- والزرار يفشل — أو تخفي صنايعي ليه فلوس.
-- ---------------------------------------------------------------------------
/* الـview عليها security_invoker، فبتتقرا بصلاحية اللي بيقرا — والشاشة
   بتقراها كـauthenticated. القراءة نفسها جزء من الاختبار: لو الدالة اللي
   الـview بتناديها مش متاحة للدور ده، الشاشة بتقع. */
set local role authenticated;
select is(
  (select remaining_due from public.v_ui_workers
    where id = 'e7600000-0000-0000-0000-000000000001'),
  (select due_before from t032_state) - 5000::numeric,
  'الشاشة بتعرض نفس المستحق اللي السيرفر بيحسبه للشهري');

select n,label,detail from tap.results where not ok;
select * from finish();
rollback;
