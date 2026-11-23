-- =============================================================================
-- 0015 — RLS and grants
--
-- The publishable key ships to every browser, so it must be worthless on its
-- own. Two layers enforce that:
--
--   1. anon gets no table privileges at all -> every request is 401
--   2. authenticated can select, but RLS limits rows to what the signed-in
--      profile is allowed to see; all writes go through SECURITY DEFINER RPCs
--      that check a permission themselves.
--
-- Reads are permission-gated per module, mirroring the reference: a foreman
-- cannot read the expense ledger even though the table exists.
-- =============================================================================

-- Nothing for anonymous, anywhere.
revoke all on all tables    in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke all on all functions in schema public from anon;
alter default privileges in schema public revoke all on tables    from anon;
alter default privileges in schema public revoke all on sequences from anon;

grant usage on schema public to authenticated;

-- Read access, table by table, gated on the permission that guards it.
do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('customers',               'customer.view'),
      ('employees',               'employee.view'),
      ('items',                   'inventory.view'),
      ('warehouses',              'inventory.view'),
      ('machines',                'machine.view'),
      ('machine_maintenance',     'machine.view'),
      ('expense_categories',      'expense.view'),
      ('reject_reasons',          'production.order.view'),
      ('workflow_templates',      'production.order.view'),
      ('workflow_template_stages','production.order.view'),
      ('production_orders',       'production.order.view'),
      ('production_order_stages', 'production.order.view'),
      ('bundles',                 'production.order.view'),
      ('work_assignments',        'production.order.view'),
      ('work_receipts',           'production.order.view'),
      ('work_receipt_rejects',    'production.order.view'),
      ('deliveries',              'production.order.view'),
      ('inventory_transactions',  'inventory.view'),
      ('fabric_movements',        'inventory.view'),
      ('fabric_movement_lines',   'inventory.view'),
      ('financial_accounts',      'account.view'),
      ('financial_transactions',  'account.view'),
      ('expenses',                'expense.view'),
      ('purchases',               'expense.view'),
      ('purchase_lines',          'expense.view'),
      ('invoices',                'customer.financial.view'),
      ('invoice_lines',           'customer.financial.view'),
      ('credit_notes',            'customer.financial.view'),
      ('customer_payments',       'customer.financial.view'),
      ('payment_allocations',     'customer.financial.view'),
      ('worker_payments',         'worker.payroll.view'),
      ('profiles',                'dashboard.view'),
      ('roles',                   'system.user.view'),
      ('permissions',             'dashboard.view'),
      ('role_permissions',        'system.user.view'),
      ('user_roles',              'system.user.view'),
      ('user_permissions',        'system.user.view'),
      ('audit_events',            'audit.view')
    ) as t(tbl, perm)
  loop
    execute format('alter table public.%I enable row level security', r.tbl);
    execute format('grant select on public.%I to authenticated', r.tbl);
    execute format(
      'drop policy if exists %I on public.%I',
      'read_' || r.tbl, r.tbl);
    execute format(
      'create policy %I on public.%I for select to authenticated using (public.has_permission(%L))',
      'read_' || r.tbl, r.tbl, r.perm);
  end loop;
end $$;

-- Views cannot carry a policy. `security_invoker` makes the view run as the
-- caller, so the policies on the tables underneath decide what is visible.
do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('v_audit_log',             'audit.view'),
      ('v_account_balances',      'account.view'),
      ('v_customer_balances',     'customer.financial.view'),
      ('v_customer_fabric',       'inventory.view'),
      ('v_machine_summary',       'machine.view'),
      ('v_order_quantities',      'production.order.view'),
      ('v_order_stage_progress',  'production.order.view'),
      ('v_supply_stock',          'inventory.view'),
      ('v_template_stage_rates',  'production.order.view'),
      ('v_worker_balances',       'worker.financial.view')
    ) as t(tbl, perm)
  loop
    execute format('alter view public.%I set (security_invoker = true)', r.tbl);
    execute format('grant select on public.%I to authenticated', r.tbl);
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- profiles needs one extra rule: you can always read your own row, otherwise
-- signing in would fail before any permission is known.
-- -----------------------------------------------------------------------------
drop policy if exists read_profiles on public.profiles;
create policy read_profiles on public.profiles
  for select to authenticated
  using (id = auth.uid() or public.has_permission('system.user.view'));

-- -----------------------------------------------------------------------------
-- Functions: authenticated may call, anon may not.
-- -----------------------------------------------------------------------------
do $$
declare
  f record;
begin
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
  loop
    execute format('revoke all on function %s from anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;

-- Sequences are needed by the RPCs, not by the client.
grant usage, select on all sequences in schema public to authenticated;

-- -----------------------------------------------------------------------------
-- Storage bucket for employee ID documents. Supabase provides the storage
-- schema; a plain Postgres used for local checks does not, so skip it there.
-- -----------------------------------------------------------------------------
do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets (id, name, public)
    values ('employee-documents', 'employee-documents', false)
    on conflict (id) do nothing;
  end if;
end $$;
