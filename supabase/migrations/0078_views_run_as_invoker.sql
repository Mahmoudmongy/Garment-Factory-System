-- ============================================================================
-- 0078 — كل الـviews بتحترم RLS تاني
--
-- المشكلة: create or replace view بيرجّع reloptions للوضع الافتراضي، يعني
-- security_invoker بيتشال. 0073 و0074 أعادوا بناء v_ui_cut_orders و
-- v_ui_bundles من غير ما يعيدوا ضبط العلم، والنتيجة إن الـview بيشتغل
-- بصلاحية المالك وبيقرا فوق RLS — أي مستخدم authenticated يشوف كل الصفوف،
-- مش صفوفه بس. 0077 عمل نفس الغلطة مع v_ui_workers.
--
-- الحل: نضبط العلم على الـviews اللي فقدته. الفحص في tools/test_rpc_contract.py
-- بيفحص كل الـviews، فأي create or replace جديد لازم يعيد ضبط العلم بعده.
-- ============================================================================

alter view public.v_ui_bundles set (security_invoker = true);
alter view public.v_ui_cut_orders set (security_invoker = true);
alter view public.v_ui_workers set (security_invoker = true);
