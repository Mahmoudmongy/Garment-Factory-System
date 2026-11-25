-- Separate root authority from the operational manager and lock down foreman.
begin;
select plan(18);

-- The legacy admin role is now a normal manager role. The existing seeded
-- administrator identity is migrated to the dedicated root role.
select ok(
  (select is_superuser from public.roles where code = 'super_admin'),
  'super_admin is the only dedicated root role');

select ok(
  not (select is_superuser from public.roles where code = 'admin'),
  'admin is a normal manager role, not a superuser');

select ok(
  exists (
    select 1 from public.user_roles ur
    join public.roles r on r.id = ur.role_id
    where ur.profile_id = '11111111-1111-1111-1111-111111111111'
      and r.code = 'super_admin'
  ),
  'the existing root login is preserved under super_admin');

-- A deny override cannot reduce the root account's permissions.
insert into public.user_permissions (profile_id, permission_key, effect)
values ('11111111-1111-1111-1111-111111111111', 'account.view', 'deny')
on conflict (profile_id, permission_key) do update set effect = 'deny';

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
set local role authenticated;
select ok(public.is_super_admin(), 'the root identity is recognized');
select ok(public.has_permission('account.view'), 'a deny cannot restrict Super Admin');
reset role;

-- Create a manager and an ordinary worker for boundary tests.
insert into auth.users (id, email)
values ('a1000000-0000-0000-0000-000000000001', 'manager@factory.internal'),
       ('a1000000-0000-0000-0000-000000000002', 'boundary-worker@factory.internal')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name, is_active)
values ('a1000000-0000-0000-0000-000000000001', 'manager_test', 'مدير اختبار', true),
       ('a1000000-0000-0000-0000-000000000002', 'worker_test', 'عامل اختبار', true)
on conflict (id) do nothing;

insert into public.user_roles (profile_id, role_id)
select 'a1000000-0000-0000-0000-000000000001', id from public.roles where code = 'admin'
on conflict do nothing;

insert into public.user_roles (profile_id, role_id)
select 'a1000000-0000-0000-0000-000000000002', id from public.roles where code = 'worker'
on conflict do nothing;

set local request.jwt.claims = '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select ok(public.has_permission('system.user.manage'), 'manager can administer ordinary users');
select ok(public.has_permission('system.permission.manage'), 'manager can assign job-based permissions');

select is(
  (select count(*)::integer from public.v_ui_users where username = 'admin'),
  0,
  'manager cannot see the Super Admin account in the user directory');

select is(
  (select count(*)::integer from public.profiles where id = '11111111-1111-1111-1111-111111111111'),
  0,
  'manager cannot read the Super Admin profile directly');

select is(
  (select count(*)::integer from public.roles where code = 'super_admin'),
  0,
  'manager cannot read the Super Admin role definition');

select is(
  (select count(*)::integer from public.user_roles where profile_id = '11111111-1111-1111-1111-111111111111'),
  0,
  'manager cannot read Super Admin role assignments');

select is(
  (select count(*)::integer from public.user_permissions where profile_id = '11111111-1111-1111-1111-111111111111'),
  0,
  'manager cannot read Super Admin permission overrides');

select throws_ok(
  $$ select public.rpc_assign_role(
       'a1000000-0000-0000-0000-000000000002', 'super_admin', 'اختبار منع التصعيد') $$,
  'P0001', 'only Super Admin can assign the Super Admin role',
  'manager cannot assign the Super Admin role');

select throws_ok(
  $$ select public.rpc_set_profile_active(
       '11111111-1111-1111-1111-111111111111', false, 'اختبار حماية الحساب') $$,
  'P0001', 'Super Admin account is protected',
  'manager cannot disable the Super Admin account');

select lives_ok(
  $$ select public.rpc_set_user_permission(
       'a1000000-0000-0000-0000-000000000002',
       'inventory.reverse', 'grant', 'صلاحية إضافية حسب الوظيفة') $$,
  'manager can grant an additional catalogue permission');

reset role;
set local request.jwt.claims = '{"sub":"a1000000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;
select ok(public.has_permission('inventory.reverse'), 'the additional permission is effective for the target user');
reset role;

-- Foreman is operational only: no pay, worker balance, customer finance or cash.
select ok(
  not exists (
    select 1 from public.role_permissions rp
    join public.roles r on r.id = rp.role_id
    where r.code = 'foreman'
      and rp.permission_key in (
        'worker.financial.view', 'worker.payroll.view',
        'worker.payment.create', 'worker.payroll.manage',
        'account.view', 'customer.financial.view', 'reports.view'
      )
  ),
  'foreman has no payroll, worker-balance, customer-finance or reports access');

select ok(
  exists (
    select 1 from public.role_permissions rp
    join public.roles r on r.id = rp.role_id
    where r.code = 'foreman' and rp.permission_key = 'production.assignment.create'
  ),
  'foreman retains work assignment permission');

select * from finish();
rollback;
