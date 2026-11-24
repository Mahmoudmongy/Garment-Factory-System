-- =============================================================================
-- 0057 — Run v_ui_users as the caller
--
-- 0056 created the view without security_invoker, so it ran with the owner's
-- rights and bypassed row-level security. The deploy workflow caught it:
--   FAILED: views bypass row-level security -> v_ui_users
--
-- The leak was real and wide: any signed-in account could read every row of
-- profiles, user_roles and user_permissions through the view — every username,
-- every role, and the full override matrix for each. With security_invoker the
-- policies underneath decide: read_profiles already lets a caller see their own
-- row, and the rest needs system.user.view.
--
-- The label_settings policy in 0056 is deliberately left alone: paper sizes are
-- print geometry, readable by any signed-in session, and writing them already
-- needs system.settings.manage.
-- =============================================================================

alter view public.v_ui_users set (security_invoker = true);

comment on view public.v_ui_users is
  'قائمة المستخدمين للشاشة: الحساب + دوره + استثناءاته + الموظف المرتبط. '
  'بتشتغل بصلاحية القارئ، فحاجات الغير محتاجة system.user.view.';
