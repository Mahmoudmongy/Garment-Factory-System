-- ============================================================================
-- 0079 — v_ui_workers تشتغل للشاشة تاني
--
-- 0076 منحت fn_worker_due لـservice_role بس، و0077 خلّت v_ui_workers تناديها
-- وتشتغل بصلاحية اللي بيقرا (security_invoker). الشاشة بتقرا الـview
-- كـauthenticated، فكل قراءة بترمي:
--   permission denied for function fn_worker_due
-- يعني شاشة الصرف وكارت الصنايعي بيقعوا بالكامل — مش أرقام غلط، الشاشة نفسها.
--
-- الدالة security definer وstable وبتقرا بس، زي fn_order_costs اللي مناحة
-- لـauthenticated لنفس السبب (view بيستخدمها). والمستحق أصلًا ظاهر في
-- v_ui_workers، فمفيش حاجة جديدة بتتكشف.
-- ============================================================================

grant execute on function public.fn_worker_due(uuid) to authenticated;
