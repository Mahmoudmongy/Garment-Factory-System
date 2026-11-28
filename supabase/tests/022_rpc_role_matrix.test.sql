-- Role matrix regression: exercise direct RPCs as independent JWT identities.
begin;
select plan(40);

-- ---------------------------------------------------------------- fixtures
insert into auth.users (id, email) values
 ('22222222-2222-2222-2222-222222222222', 'tst_role_accountant@local'),
 ('33333333-3333-3333-3333-333333333333', 'tst_role_accountant_viewer@local'),
 ('44444444-4444-4444-4444-444444444444', 'tst_role_storekeeper@local'),
 ('55555555-5555-5555-5555-555555555555', 'tst_role_foreman@local'),
 ('66666666-6666-6666-6666-666666666666', 'tst_role_worker@local'),
 ('77777777-7777-7777-7777-777777777777', 'tst_role_viewer@local'),
 ('88888888-8888-8888-8888-888888888888', 'tst_role_none@local'),
 ('99999999-9999-9999-9999-999999999999', 'tst_role_factory_manager@local'),
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'tst_role_production_manager@local')
on conflict (id) do nothing;

insert into public.employees (id, code, full_name, craft_stages, status)
values ('e3000000-0000-0000-0000-000000000001', 'TSTR_WORKER', 'عامل اختبار الصلاحيات',
        '{finish}', 'active')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name, employee_id)
values
 ('22222222-2222-2222-2222-222222222222', 'tst_role_accountant', 'محاسب اختبار', null),
 ('33333333-3333-3333-3333-333333333333', 'tst_role_accountant_viewer', 'محاسب مشاهدة اختبار', null),
 ('44444444-4444-4444-4444-444444444444', 'tst_role_storekeeper', 'أمين مخزن اختبار', null),
 ('55555555-5555-5555-5555-555555555555', 'tst_role_foreman', 'رئيس عمال اختبار', null),
 ('66666666-6666-6666-6666-666666666666', 'tst_role_worker', 'عامل اختبار', 'e3000000-0000-0000-0000-000000000001'),
 ('77777777-7777-7777-7777-777777777777', 'tst_role_viewer', 'مشاهدة اختبار', null),
 ('88888888-8888-8888-8888-888888888888', 'tst_role_none', 'بدون دور', null),
 ('99999999-9999-9999-9999-999999999999', 'tst_role_factory_manager', 'مدير مصنع اختبار', null),
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'tst_role_production_manager', 'مدير إنتاج اختبار', null)
on conflict (id) do update set employee_id = excluded.employee_id;

delete from public.user_roles
 where profile_id in (
 '22222222-2222-2222-2222-222222222222',
 '33333333-3333-3333-3333-333333333333',
 '44444444-4444-4444-4444-444444444444',
 '55555555-5555-5555-5555-555555555555',
 '66666666-6666-6666-6666-666666666666',
 '77777777-7777-7777-7777-777777777777',
 '88888888-8888-8888-8888-888888888888',
 '99999999-9999-9999-9999-999999999999',
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
);
insert into public.user_roles (profile_id, role_id)
select x.profile_id, r.id
  from (values
   ('22222222-2222-2222-2222-222222222222'::uuid, 'accountant'),
   ('33333333-3333-3333-3333-333333333333'::uuid, 'accountant_viewer'),
   ('44444444-4444-4444-4444-444444444444'::uuid, 'storekeeper'),
   ('55555555-5555-5555-5555-555555555555'::uuid, 'foreman'),
   ('66666666-6666-6666-6666-666666666666'::uuid, 'worker'),
   ('77777777-7777-7777-7777-777777777777'::uuid, 'viewer'),
   ('99999999-9999-9999-9999-999999999999'::uuid, 'factory_manager'),
   ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid, 'production_manager')
  ) as x(profile_id, role_code)
  join public.roles r on r.code = x.role_code
on conflict do nothing;

insert into public.employee_pay_terms (employee_id, pay_basis, piece_rate, effective_from)
values ('e3000000-0000-0000-0000-000000000001', 'piece', 7, current_date - 1)
on conflict do nothing;

set local role authenticated;

-- Factory manager: broad production, inventory and reporting access is granted
-- by the factory_manager role, not by the UI hiding or showing navigation items.
select set_config('request.jwt.claims',
  '{"sub":"99999999-9999-9999-9999-999999999999","role":"authenticated"}', true);
select lives_ok('select * from public.rpc_open_work()',
                'factory manager can read the production assignment queue');
select lives_ok('select * from public.rpc_customer_supply_stock()',
                'factory manager can read customer-owned supply balances');
select lives_ok('select public.rpc_alerts()',
                'factory manager can read the protected dashboard alerts');
-- A period with no orders keeps this assertion independent of whatever demo
-- data shares the database. The call still proves the guard: a role without
-- account.view or reports.view raises E_FORBIDDEN instead of returning rows.
select is((select count(*)::integer from public.fn_order_costs(date '1900-01-01', date '1900-12-31')),
          0, 'factory manager can read guarded order costing');

-- Production manager has production, inventory and report scope, but the
-- tests use direct RPC calls so UI visibility cannot conceal a missing guard.
select set_config('request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","role":"authenticated"}', true);
select lives_ok('select * from public.rpc_open_work()',
                'production manager can read the production assignment queue');
select lives_ok('select * from public.rpc_customer_supply_stock()',
                'production manager can read customer-owned supply balances');
select lives_ok('select public.rpc_alerts()',
                'production manager can read the protected dashboard alerts');
select is((select count(*)::integer from public.fn_order_costs(date '1900-01-01', date '1900-12-31')),
          0, 'production manager can read guarded order costing');

-- Accountant: can read costing, but cannot run production assignment actions.
select set_config('request.jwt.claims',
  '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
select ok(public.has_permission('account.view'), 'accountant has account.view');
select ok(not public.has_permission('production.assignment.create'), 'accountant cannot assign work');
select is((select count(*)::integer from public.fn_order_costs(date '1900-01-01', date '1900-12-31')),
          0, 'accountant can call guarded costing read without seeing unrelated rows');
select throws_ok('select * from public.rpc_open_work()', 'P0001', null,
                 'accountant cannot call open-work RPC');

-- Accountant view-only: can read permitted financial/inventory reports, but
-- cannot create a delivery or return.
select set_config('request.jwt.claims',
  '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', true);
select lives_ok('select * from public.rpc_customer_supply_stock()',
                'accountant viewer can read customer supply balances');
select throws_ok('select public.rpc_create_delivery_lines(null, ''[]''::jsonb)',
                 'P0001', null, 'accountant viewer cannot create delivery');
select throws_ok('select public.rpc_create_customer_return(null, ''[]''::jsonb)',
                 'P0001', null, 'accountant viewer cannot create customer return');
select throws_ok('select * from public.rpc_order_cost_overhead_lines(null)',
                 'P0001', 'production order not found',
                 'accountant viewer can call overhead detail after passing finance permission');

-- Storekeeper: can read inventory and delivery records, but cannot see the
-- assignment queue or worker balances. A missing document must reach NOT_FOUND,
-- not FORBIDDEN, proving the role passed the permission check.
select set_config('request.jwt.claims',
  '{"sub":"44444444-4444-4444-4444-444444444444","role":"authenticated"}', true);
select lives_ok('select * from public.rpc_customer_supply_stock()',
                'storekeeper can read customer supply balances');
select throws_ok('select public.rpc_create_delivery_lines(null, ''[]''::jsonb)',
                 'P0001', 'enter at least one delivery line',
                 'storekeeper delivery RPC validates payload after permission');
select throws_ok('select * from public.rpc_open_work()', 'P0001', null,
                 'storekeeper cannot read the worker assignment queue');
select throws_ok(
  'select public.rpc_create_customer_return(null, ''[{"delivery_line_id":"71000000-0000-0000-0000-000000000001","quantity":1,"reason":"سبب","disposition":"stock"}]''::jsonb, current_date, null, ''storekeeper_return_probe'')',
  'P0001', 'delivery document not found',
  'storekeeper has return permission and reaches delivery lookup');
select throws_ok(
  'select public.rpc_void_customer_return(null, ''سبب عكس'', ''storekeeper-void'')',
  'P0001', 'return document not found',
  'storekeeper has permission to reverse a return but needs an existing document');

-- Foreman: can manage assignments and look up bundles, but cannot read customer
-- inventory balances or financial costing.
select set_config('request.jwt.claims',
  '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', true);
select lives_ok('select * from public.rpc_open_work()',
                'foreman can read open work');
select lives_ok('select * from public.rpc_list_workers()',
                'foreman can list workers for assignment');
select throws_ok('select public.rpc_bundle_lookup(''NOT-A-REAL-BUNDLE'')',
                  'P0001', 'code NOT-A-REAL-BUNDLE not found',
                  'foreman passes the permission guard and reaches bundle lookup');
select throws_ok('select * from public.rpc_customer_supply_stock()', 'P0001', null,
                 'foreman cannot read customer supply balances');
select throws_ok('select * from public.fn_order_costs(date ''1900-01-01'', date ''2999-12-31'')',
                 'P0001', null, 'foreman cannot read costing');
select throws_ok('select * from public.rpc_order_cost_overhead_lines(null)',
                 'P0001', 'costing requires account.view or reports.view',
                 'foreman cannot call overhead detail RPC');
select is((select count(*)::integer from public.worker_payments), 0,
          'foreman cannot read worker payment balances directly');
select is((select count(*)::integer from public.worker_payment_allocations), 0,
          'foreman cannot read worker payment allocations directly');

-- Worker: self-service endpoints use the linked employee only; broad queue,
-- inventory and costing endpoints are denied.
select set_config('request.jwt.claims',
  '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', true);
select is((public.rpc_my_work() ->> 'employee_id'),
          'e3000000-0000-0000-0000-000000000001',
          'worker sees only their own work identity');
select is((public.rpc_my_pay() ->> 'employee_id'),
          'e3000000-0000-0000-0000-000000000001',
          'worker sees only their own pay identity');
select throws_ok('select * from public.rpc_open_work()', 'P0001', null,
                 'worker cannot call the factory-wide open-work RPC');
select throws_ok('select * from public.rpc_customer_supply_stock()', 'P0001', null,
                 'worker cannot read customer supply balances');
select throws_ok('select * from public.fn_order_costs(date ''1900-01-01'', date ''2999-12-31'')',
                 'P0001', null, 'worker is explicitly denied costing rows');

-- Viewer has the explicitly assigned read scopes but no production assignment.
select set_config('request.jwt.claims',
  '{"sub":"77777777-7777-7777-7777-777777777777","role":"authenticated"}', true);
select lives_ok('select * from public.rpc_customer_supply_stock()',
                'viewer role can read its permitted inventory scope');
select throws_ok('select * from public.rpc_open_work()', 'P0001', null,
                 'viewer role cannot read the assignment queue');

-- User without any role: no broad RPC access.
select set_config('request.jwt.claims',
  '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}', true);
select throws_ok('select * from public.rpc_customer_supply_stock()', 'P0001', null,
                 'no-role user cannot read customer supply balances');
select throws_ok('select * from public.rpc_list_workers()', 'P0001', null,
                 'no-role user cannot list workers');

-- Administrator superuser retains the intended complete scope.
select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', true);
select lives_ok('select * from public.rpc_open_work()', 'admin can read open work');
select lives_ok('select public.rpc_alerts()', 'admin can read factory alerts');

reset role;
select n, label, detail from tap.results where not ok;
select * from finish();
rollback;
