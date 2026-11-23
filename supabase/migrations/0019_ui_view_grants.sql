-- =============================================================================
-- 0019 — Grants for the UI read models
--
-- These views are created in 0018, so their grants cannot live in 0015. Each
-- view is readable only with the permission its underlying data requires, and
-- runs as the caller (security_invoker) so row-level rules still apply.
-- =============================================================================

do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('v_ui_orders',        'production.order.view'),
      ('v_ui_order_stages',  'production.order.view'),
      ('v_ui_bundles',       'production.order.view'),
      ('v_ui_workers',       'employee.view'),
      ('v_ui_customers',     'customer.view'),
      ('v_ui_accounts',      'account.view'),
      ('v_ui_stock',         'inventory.view'),
      ('v_ui_fabric',        'inventory.view'),
      ('v_ui_costing',       'reports.view'),
      ('v_ui_expenses',      'expense.view')
    ) as t(tbl, perm)
  loop
    execute format('alter view public.%I set (security_invoker = true)', r.tbl);
    execute format('revoke all on public.%I from anon', r.tbl);
    execute format('grant select on public.%I to authenticated', r.tbl);
  end loop;
end;
$$;
