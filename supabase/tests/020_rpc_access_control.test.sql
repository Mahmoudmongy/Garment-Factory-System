-- Direct RPC access must be permission-checked, and internal helpers must not
-- be callable from the exposed public schema.
begin;
select plan(33);

select ok(not has_function_privilege('anon', 'public.rpc_create_customer(jsonb,text)', 'EXECUTE'),
          'anon cannot execute application RPCs');
select ok(not has_schema_privilege('anon', 'public', 'USAGE'),
          'anon cannot resolve objects in the exposed public schema');
select is(
  (select count(*)::integer
     from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.prokind='f' and p.prosecdef
      and has_function_privilege('anon', p.oid, 'EXECUTE')),
  0, 'anon cannot execute any SECURITY DEFINER function in public');
select ok(not has_function_privilege('anon', 'public.has_permission(text)', 'EXECUTE'),
          'anon cannot execute the permission-check helper');
select is(
  (select count(*)::integer
     from pg_proc p
    where p.pronamespace='public'::regnamespace
      and p.prokind='f'
      and left(p.proname, 4) = 'rpc_'
      and lower(p.prosrc) not like '%fn_require%'
      and lower(p.prosrc) not like '%has_permission%'
      and lower(p.prosrc) not like '%auth.uid%'),
  0, 'every public RPC has an explicit permission guard or a self-scoped identity predicate');
select is(
  (select count(*)::integer
     from pg_proc p
    where p.pronamespace='public'::regnamespace
      and p.prokind='f' and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') not ilike '%search_path=%'),
  0, 'every SECURITY DEFINER function pins its search_path');
select ok(not has_schema_privilege('authenticated', 'public', 'CREATE'),
          'authenticated users cannot create shadow objects in the trusted public schema');
select is(
  (select count(*)::integer
     from pg_proc p
    where p.pronamespace='public'::regnamespace
      and p.prokind='f' and p.prosecdef
      and not has_function_privilege('service_role', p.oid, 'EXECUTE')),
  0, 'trusted service_role retains execution of all SECURITY DEFINER functions');
select is(
  (select count(*)::integer
     from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.prokind='f' and p.prosecdef
      and has_function_privilege('authenticated', p.oid, 'EXECUTE')
      and p.proname not like 'rpc\_%' escape E'\\'
      /* Helpers a security_invoker view calls: the view runs as the reader,
         so the reader needs EXECUTE on everything inside it. fn_order_costs,
         fn_worker_due, fn_money and fn_receipt_paid are all read-only and
         already surface their value through the view, so nothing new is
         exposed. fn_receipt_paid sums allocations for one receipt id and is
         reached only through v_ui_worker_receipts, whose SELECT is RLS-scoped. */
      and p.proname not in ('has_permission', 'fn_order_costs', 'fn_worker_due',
                            'fn_money', 'fn_receipt_paid', 'fn_can_see_earnings',
                            'is_super_admin', 'is_super_admin_profile', 'is_super_admin_role')),
  0, 'authenticated cannot execute internal SECURITY DEFINER helpers');
select ok(has_function_privilege('authenticated', 'public.rpc_create_customer(jsonb,text)', 'EXECUTE'),
          'authenticated can execute the RPC surface');
select ok(has_function_privilege('authenticated', 'public.has_permission(text)', 'EXECUTE'),
          'authenticated can evaluate the permission helper used by RLS');
select ok(not has_function_privilege('authenticated', 'public.fn_audit(text,text,text,jsonb,jsonb,text,jsonb)', 'EXECUTE'),
          'authenticated cannot call the audit writer directly');
select ok(not has_function_privilege('authenticated', 'public.fn_remember(text,text,text,jsonb)', 'EXECUTE'),
          'authenticated cannot call the idempotency writer directly');
select ok(not has_function_privilege('authenticated', 'public.fn_require(text)', 'EXECUTE'),
          'authenticated cannot call the internal permission helper directly');
select ok(has_function_privilege('authenticated', 'public.rpc_create_delivery_lines(uuid,jsonb,date,text,text)', 'EXECUTE'),
          'authenticated can execute the line-level delivery RPC');
select ok(not has_function_privilege('authenticated', 'public.rpc_create_delivery(uuid,integer,date,text,text)', 'EXECUTE'),
          'authenticated cannot use the legacy total-only delivery RPC');
select ok(has_function_privilege('authenticated', 'public.rpc_create_customer_return(uuid,jsonb,date,text,text)', 'EXECUTE'),
          'authenticated can execute the permission-checked customer return RPC');
select ok(has_function_privilege('authenticated', 'public.rpc_void_customer_return(uuid,text,text)', 'EXECUTE'),
          'authenticated can execute the permission-checked return reversal RPC');
select ok(has_function_privilege('authenticated', 'public.fn_order_costs(date,date)', 'EXECUTE'),
          'authenticated can reach the guarded costing function used by the costing view');
select ok(has_function_privilege('authenticated', 'public.rpc_order_cost_overhead_lines(uuid)', 'EXECUTE'),
          'authenticated can call guarded overhead detail RPC');
select ok(has_function_privilege('service_role', 'public.rpc_order_cost_overhead_lines(uuid)', 'EXECUTE'),
          'service_role can call trusted overhead detail RPC');
select ok(has_function_privilege('service_role', 'public.fn_audit(text,text,text,jsonb,jsonb,text,jsonb)', 'EXECUTE'),
          'service_role retains trusted backend execution');
select ok(
  has_function_privilege('service_role', 'public.rpc_create_delivery_lines(uuid,jsonb,date,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.rpc_create_customer_return(uuid,jsonb,date,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.rpc_void_customer_return(uuid,text,text)', 'EXECUTE'),
  'service_role retains trusted execution for new delivery and return RPCs');

-- The TAP helpers are granted only in this throwaway test database by the test
-- runner. Their temporary grant is not part of the product migration.
set local request.jwt.claims = '{"sub":"99999999-9999-9999-9999-999999999999","role":"authenticated"}';
set local role authenticated;

select throws_ok('select * from public.rpc_open_work()', 'P0001', null,
                 'rpc_open_work rejects a signed-in user without assignment permission');
select throws_ok('select * from public.rpc_customer_supply_stock()', 'P0001', null,
                 'customer supply balances require inventory.view');
select throws_ok('select * from public.rpc_list_workers()', 'P0001', null,
                 'worker directory requires assignment permission');
select throws_ok('select public.rpc_bundle_lookup(''NOT-A-REAL-BUNDLE'')', 'P0001', null,
                 'bundle lookup requires assignment permission before lookup');
select throws_ok('select public.rpc_alerts()', 'P0001', null,
                 'factory-wide alerts require reports.view');
select throws_ok('select public.rpc_create_customer_return(null, ''[]''::jsonb)', 'P0001', null,
                 'customer return RPC rejects a user without return permission');
select throws_ok('select public.rpc_void_customer_return(null, ''سبب'', ''no-permission'')', 'P0001', null,
                 'return reversal RPC rejects a user without return permission');
select throws_ok('select * from public.fn_order_costs(date ''1900-01-01'', date ''2999-12-31'')',
                 'P0001', null, 'costing function explicitly denies users without finance/report permission');
select throws_ok('select * from public.v_ui_costing',
                 'P0001', null, 'costing view cannot be used to bypass the function permission guard');
select throws_ok('select * from public.rpc_order_cost_overhead_lines(''61000000-0000-0000-0000-000000000001'')',
                 'P0001', null, 'unprivileged user cannot call overhead detail RPC');

reset role;
select n, label, detail from tap.results where not ok;
select * from finish();
rollback;
