-- ============================================================================
-- 0122 — v_worker_due للمكتب اللي له أجور، مش لكل من يقرأ كارت الصنايعي
--
-- المستحق بيتحسب بـfn_worker_due وهي security definer، يعني بتقرا
-- work_receipts وworker_payments بغض النظر عن RLS. الـview نفسه مكانش فيه
-- أي فلتر، فبقى أي مستخدم يقدر يقرا employees — رئيس العمال بـ
-- worker.profile.view أو الـviewer بـproduction.order.view — يشوف أجر
-- ومدفوعات ومستحق كل الصنايعية.
--
-- v_ui_workers بيخفي المبالغ بنفس الحارس fn_can_see_earnings، والاختبار 014
-- بيثبت إن العرض ده المفروض يرجّع صفر صفوف لغير المكتب. الفلتر هنا بيرجّع
-- نفس القاعدة: employee.view أو worker.payroll.view.
--
-- الصف الشخصي مستثنى بقصد: rpc_my_pay (بوابة الصنايعي) بتقرأ من العرض ده
-- تحت صلاحية المالك، فلازم تلاقي صف صاحب الحساب وإلا الأجر يرجع null.
-- ============================================================================
begin;

create or replace view public.v_worker_due
with (security_invoker = true) as
  select
    e.id           as employee_id,
    e.code,
    e.full_name,
    public.fn_money(public.fn_worker_due(e.id) + coalesce(p.paid, 0)) as earned_total,
    public.fn_money(coalesce(p.paid, 0)) as paid_total,
    public.fn_money(public.fn_worker_due(e.id)) as due_total
  from public.employees e
  left join lateral (
    select sum(wr.amount) as earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = e.id
  ) r on true
  left join lateral (
    select sum(wp.amount) as paid
      from public.worker_payments wp
     where wp.employee_id = e.id and wp.status = 'active'
  ) p on true
 where public.fn_can_see_earnings()
    or e.id = (select pr.employee_id from public.profiles pr where pr.id = auth.uid());

comment on view public.v_worker_due is
  'مستحق الصنايعية للمكتب المالي (employee.view أو worker.payroll.view)، ولكل حساب صفه الشخصي فقط.';

commit;
