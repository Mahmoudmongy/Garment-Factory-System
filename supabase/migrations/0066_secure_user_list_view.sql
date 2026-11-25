-- 0066 — ensure the user-management view obeys caller RLS policies.
-- PostgreSQL views are security-definer by default; without security_invoker,
-- querying v_ui_users can bypass the row policies added in 0065.
begin;

alter view public.v_ui_users set (security_invoker = true);

commit;
