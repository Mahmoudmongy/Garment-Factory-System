-- 0092 — v_ui_worker_receipts was unreadable by every signed-in user.
--
-- 0061 revoked EXECUTE on every public-schema function from PUBLIC, anon and
-- authenticated, then re-opened only the RPC contract. Internal fn_* helpers
-- are deliberately owner-only, and each view that needs one carries its own
-- narrow grant (0064 for fn_money, 0079 for fn_worker_due, 0091 for
-- fn_can_see_earnings).
--
-- fn_receipt_paid was missed. 0075 already made v_ui_worker_receipts
-- security_invoker, so the caller's own EXECUTE is checked at read time and the
-- whole view failed with 42501 "permission denied for function fn_receipt_paid".
-- That took the wage screen down for everyone, super_admin included, because the
-- permission check is on the function, not on a row.
--
-- The function stays security definer: it only sums allocations for one receipt
-- id, and the caller still reaches the view through RLS on work_receipts. The
-- grant is the minimum that makes the existing view work.

begin;

grant execute on function public.fn_receipt_paid(uuid) to authenticated;

commit;
