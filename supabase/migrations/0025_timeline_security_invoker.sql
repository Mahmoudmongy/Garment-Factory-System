-- =============================================================================
-- 0025 — Run v_order_timeline as the caller
--
-- 0024 created the view without security_invoker, so it ran with the owner's
-- rights and bypassed row-level security. The contract test caught it:
--   FAILED: views bypass row-level security -> v_order_timeline
-- Every other UI view sets security_invoker, so policies still apply.
-- =============================================================================

alter view public.v_order_timeline set (security_invoker = true);
