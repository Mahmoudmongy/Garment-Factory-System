-- ============================================================================
-- 0091 — رئيس الصنايعية يقدر يقرا الصنايعية والعملاء اللي شغله محتاجهم
--
-- ثلاثة مقاطع مقفولة على رئيس الصنايعية رغم إنه صاحب الشغل:
--
--   employees        — سياسة read_employees بتطلب employee.view. رئيس
--                      الصنايعية عنده production.assignment.create بس، فقائمة
--                      الصنايعية في نافذة التسليم بتطلع فاضية ومستحيل يسلّم.
--
--   customers        — read_customers بتطلب customer.view. v_ui_orders بتعمل
--                      join مع customers، فالـRLS بيخفّي الأمر كله من العرض
--                      because the join row is not visible. النتيجة: رئيس
--                      الصنايعية بيفتح «أوامر التشغيل» فيلاقيها فاضية.
--
--   current_holder   — الـview بيقرا e.full_name من employees، فالاسم بيرجع
--                      NULL وبالتالي «متاح للاستلام» ما بيعرضش صفوف خالص
--                      (الشاشة بتفلتر على current_holder مش null).
--
-- مفيش توسيع صلاحيات هنا: اللي بيتغيّر هو إن الشغل اللي بيتفرّع من صلاحية
-- موجودة (production.assignment.create / production.order.view) يقرا
-- البيانات اللي هو محتاجها. القراءة نفسها محدودة: الصنايعية (بلا أجر ولا
-- رصيد)، والعملاء (اسم وكود وتليفون بس — الشاشة بتفلتر أعمدتها).
-- ============================================================================

begin;

/* ------------------------------------------------------------------ employees
   رئيس الصنايعية والجودة والمراجع محتاجين يعرفوا مين الصنايعي اللي الشغل معاه
   ومين موجود لاستلام الشغل. القراءة دي مش مالية: الأجور بتيجي من
   v_ui_workers ومن work_receipts، مش من employees.
   -------------------------------------------------------------------------- */
drop policy if exists read_employees on public.employees;

create policy read_employees on public.employees
  for select to authenticated
  using (
    public.has_permission('employee.view')
    or public.has_permission('production.assignment.create')
    or public.has_permission('production.receive')
    or public.has_permission('production.order.view')
    or public.has_permission('worker.profile.view')
  );

/* ------------------------------------------------------------------ customers
   أي حد بيشوف أمر تشغيل لازم يشوف اسم عميله. v_ui_orders بتعمل join داخلي
   مع customers، فمن غير السياسة دي الأمر نفسه بيختفي — وده اللي كان بيخلي
   «أوامر التشغيل» تطلع فاضية لرئيس الصنايعية.
   -------------------------------------------------------------------------- */
drop policy if exists read_customers on public.customers;

create policy read_customers on public.customers
  for select to authenticated
  using (
    public.has_permission('customer.view')
    or public.has_permission('production.order.view')
    or public.has_permission('production.assignment.create')
    or public.has_permission('customer.financial.view')
  );

/* ------------------------------------------------------- الصنايعية بلا أجر
   سياسة employees بقت مقروءة لرئيس الصنايعية، لكن v_ui_workers بتجمع الأجور
   والمدفوعات من work_receipts وworker_payments. من غير التعديل ده، فتح
   «رئيس العمال» كان بيكشف أرقام أجور كل الصنايعية لمستخدم مالوش أي صلاحية
   مالية. اللي معندوش employee.view أو worker.payroll.view بيشوف الأسماء
   والأكواد (اللي الشغل محتاجها) والأرقام صفر.
   -------------------------------------------------------------------------- */
/* مش security definer: جسمها مجرد نداء لـhas_permission، وهي نفسها ممنوحة
   لـauthenticated. لو خليناها definer كانت هتخرق قاعدة 020 إن كل definer
   إما rpc_ أو في قائمة المساعدات المسموحة. */
create or replace function public.fn_can_see_earnings()
returns boolean
language sql
stable
as $$
  select public.has_permission('employee.view')
      or public.has_permission('worker.payroll.view');
$$;

grant execute on function public.fn_can_see_earnings() to authenticated, service_role;

/* نفس تعريف 0077، بس أعمدة الفلوس بقت محجوبة خلف fn_can_see_earnings.
   fn_worker_due نفسها security definer، فهي بترجّع الرقم الحقيقي لأي حد
   ينادي عليها — عشان كده الحجب لازم يكون هنا في العرض مش في الدالة. */
create or replace view public.v_ui_workers as
select
  e.id,
  e.code,
  e.full_name,
  e.full_name as name,
  e.job_title,
  e.department,
  e.phone,
  e.phone2,
  e.start_date,
  e.status,
  'worker'::text as kind,
  e.status = 'active'::text as is_active,
  e.craft_stages,
  case when public.fn_can_see_earnings() then coalesce(w.earned, 0::numeric) else 0::numeric end as earnings_total,
  case when public.fn_can_see_earnings() then public.fn_worker_due(e.id) else 0::numeric end as remaining_due,
  case when public.fn_can_see_earnings() then public.fn_worker_due(e.id) else 0::numeric end as balance,
  coalesce(w.accepted, 0) as accepted_total,
  coalesce(w.rejected, 0) as rejected_total,
  case when public.fn_can_see_earnings() then coalesce(w.earned, 0::numeric) else 0::numeric end as earned_total,
  case when public.fn_can_see_earnings() then coalesce(paid.paid, 0::numeric) else 0::numeric end as paid_total,
  e.id_document_path,
  profile.id is not null as has_login,
  profile.username as login_username
from public.employees e
  left join lateral (
    select sum(wr.amount) as earned,
           sum(wr.accepted)::integer as accepted,
           sum(wr.rejected)::integer as rejected
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = e.id
  ) w on true
  left join lateral (
    select sum(wp.amount) as paid
      from public.worker_payments wp
     where wp.employee_id = e.id
  ) paid on true
  left join public.profiles profile on profile.employee_id = e.id;

/* 0078 خلّى العرض security_invoker عشان صفوف employees تخضع لسياسة القارئ،
   و create or replace بيسقط الـoption. من غيره أي حد يقدر يقرا العرض يشوف
   أجور كل الصنايعية — الحجب في fn_can_see_earnings بيحمي الأعمدة، لكن
   security_invoker هو اللي بيحمي الصفوف نفسها. */
alter view public.v_ui_workers set (security_invoker = true);

grant select on public.v_ui_workers to authenticated, service_role;

commit;
