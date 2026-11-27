-- ============================================================================
-- 0077 — v_ui_workers يحسب المستحق من أساس الأجر
--
-- المشكلة: v_ui_workers كان بيحسب المستحق كـ
--   sum(work_receipts.amount) - sum(worker_payments.amount)
-- للكل، بغض النظر عن أساس الأجر. الصنايعي بالراتب الشهري مالوش إيصالات،
-- فالمستحق بيطلع صفر أو سالب، وشاشة الصرف بتفلتر على remaining_due > 0
-- فالصنايعي الشهري مش بيظهر فيها خالص.
--
-- الحل: المستحق يجي من fn_worker_due — نفس الدالة اللي rpc_pay_worker
-- بيرفض عليها الدفع الزايد. كده الرقم اللي الشاشة بتعرضه هو بالظبط الرقم
-- اللي السيرفر هيقبله، ومستحيل يختلفوا.
-- ============================================================================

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
  coalesce(w.earned, 0::numeric) as earnings_total,
  public.fn_worker_due(e.id) as remaining_due,
  public.fn_worker_due(e.id) as balance,
  coalesce(w.accepted, 0) as accepted_total,
  coalesce(w.rejected, 0) as rejected_total,
  coalesce(w.earned, 0::numeric) as earned_total,
  coalesce(paid.paid, 0::numeric) as paid_total,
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

grant select on public.v_ui_workers to authenticated, service_role;
