-- 0064 — allow authenticated users to read the stock view's safe formatter.
--
-- v_ui_stock is a security-invoker view. It calls fn_money(numeric), a pure,
-- immutable rounding helper. Without EXECUTE for authenticated, PostgREST
-- returns SQLSTATE 42501 while loading the supplies screen, even for admins.
-- The function only rounds a numeric value and exposes no table data.

begin;

grant execute on function public.fn_money(numeric) to authenticated;

commit;
