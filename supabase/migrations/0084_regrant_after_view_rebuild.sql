-- ============================================================================
-- 0084 — منح ناقصة بعد 0080–0083
--
-- 0082 عملت drop + create لـv_ui_bundle_queue عشان تضيف عمود في النص.
-- الإسقاط شال الـgrants اللي كانت عليها، فبقيت غير مقروءة بدور authenticated
-- — يعني طابور رئيس الصنايعية بيرجع 403 في الإنتاج بس، لأن الاختبارات
-- بتشتغل بدور المالك والمالك بيتخطى فحص الصلاحيات. نفس عيب 0073 بالظبط.
--
-- والدوال الجديدة (rpc_submit_work، rpc_reject_submission، وإعادة إنشاء
-- rpc_assign_bundle) اتمنحت لـauthenticated بس. service_role دور موثوق
-- بيستخدمه السيرفر والاختبارات، والاتفاق إنه بينفذ كل دالة security definer.
--
-- الاتنين اتلقطوا بسويتات موجودة (030 و020)، مش بعين بشرية.
-- ============================================================================

begin;

grant select on public.v_ui_bundle_queue to authenticated, service_role;

grant execute on function public.rpc_submit_work(uuid, integer, integer, integer, date, text, text)
  to service_role;
grant execute on function public.rpc_reject_submission(uuid, text) to service_role;
grant execute on function public.rpc_assign_bundle(text, text, uuid) to service_role;

/* نفس العلم — الإسقاط في 0082 شاله مع باقي خصائص الـview. */
alter view public.v_ui_bundle_queue set (security_invoker = true);

commit;
