-- Direct RPC access must be permission-checked, and internal helpers must not
-- be callable from the exposed public schema.
begin;
select plan(15);

select ok(not has_function_privilege('anon', 'public.rpc_create_customer(jsonb,text)', 'EXECUTE'),
          'anon cannot execute application RPCs');
select ok(not has_schema_privilege('anon', 'public', 'USAGE'),
          'anon cannot resolve objects in the exposed public schema');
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
select ok(has_function_privilege('authenticated', 'public.fn_order_costs(date,date)', 'EXECUTE'),
          'authenticated can reach the guarded costing function used by the costing view');
select ok(has_function_privilege('service_role', 'public.fn_audit(text,text,text,jsonb,jsonb,text,jsonb)', 'EXECUTE'),
          'service_role retains trusted backend execution');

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
select is((select count(*)::integer from public.fn_order_costs(date '1900-01-01', date '2999-12-31')),
          0, 'costing function returns no rows without finance/report permission');

reset role;
select n, label, detail from tap.results where not ok;
select * from finish();
rollback;
