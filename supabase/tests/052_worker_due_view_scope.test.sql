-- v_worker_due is the payroll office view, not part of the employee card.
--
-- fn_worker_due is SECURITY DEFINER, so the view's rows carry everyone's money
-- no matter what RLS says about work_receipts. The only thing that can keep it
-- private is a guard inside the view. A foreman (worker.profile.view, no payroll
-- permission) can read the employee cards and must still see nothing here; the
-- payroll office sees the rows. 014 proves the plain worker case; this suite
-- proves the case that was leaking.
begin;
select plan(6);

select ok(
  coalesce(array_to_string(
    (select reloptions from pg_class where oid = 'public.v_worker_due'::regclass), ',')
    like '%security_invoker=true%', false),
  'v_worker_due still runs as the caller after the guard was rebuilt');

-- ---------------------------------------------------------------- fixtures
insert into auth.users (id, email)
values ('52520000-0000-0000-0000-000000000001', 'tst_due_foreman@local'),
       ('52520000-0000-0000-0000-000000000002', 'tst_due_office@local'),
       ('52520000-0000-0000-0000-000000000003', 'tst_due_worker@local')
on conflict (id) do nothing;

insert into public.employees (id, code, full_name, craft_stages, status)
values ('e5200000-0000-0000-0000-000000000001', 'TSTDUE_ONE', 'صنايعي أول', '{collar}', 'active'),
       ('e5200000-0000-0000-0000-000000000002', 'TSTDUE_TWO', 'صنايعي تاني', '{collar}', 'active')
on conflict (code) do nothing;

insert into public.profiles (id, username, display_name, employee_id)
values ('52520000-0000-0000-0000-000000000001', 'tst_due_foreman', 'رئيس عمال', null),
       ('52520000-0000-0000-0000-000000000002', 'tst_due_office', 'مكتب الأجور', null),
       ('52520000-0000-0000-0000-000000000003', 'tst_due_worker', 'صنايعي',
        'e5200000-0000-0000-0000-000000000001')
on conflict (id) do update set username = excluded.username,
                              employee_id = excluded.employee_id;

delete from public.user_roles
 where profile_id in ('52520000-0000-0000-0000-000000000001',
                      '52520000-0000-0000-0000-000000000002',
                      '52520000-0000-0000-0000-000000000003');
insert into public.user_roles (profile_id, role_id)
select p.id, r.id
  from public.profiles p
  cross join public.roles r
 where p.id in ('52520000-0000-0000-0000-000000000001',
                '52520000-0000-0000-0000-000000000002')
   and r.code = 'foreman'
on conflict do nothing;

insert into public.user_roles (profile_id, role_id)
select '52520000-0000-0000-0000-000000000003', r.id
  from public.roles r where r.code = 'worker'
on conflict do nothing;

-- The office holds the payroll permission; the foreman deliberately does not.
insert into public.user_permissions (profile_id, permission_key, effect)
values ('52520000-0000-0000-0000-000000000002', 'worker.payroll.view', 'grant')
on conflict (profile_id, permission_key) do update set effect = 'grant';

-- ------------------------------------------------------- as the foreman
set local request.jwt.claims = '{"sub":"52520000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select ok(
  (select count(*)::integer from public.employees
    where id in ('e5200000-0000-0000-0000-000000000001',
                 'e5200000-0000-0000-0000-000000000002')) = 2,
  'the foreman can still read the employee cards');

select is(
  (select count(*)::integer from public.v_worker_due
    where employee_id in ('e5200000-0000-0000-0000-000000000001',
                          'e5200000-0000-0000-0000-000000000002')),
  0, 'a foreman without payroll permission sees no wages');

-- -------------------------------------------------------- as the office
reset role;
set local request.jwt.claims = '{"sub":"52520000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::integer from public.v_worker_due
    where employee_id in ('e5200000-0000-0000-0000-000000000001',
                          'e5200000-0000-0000-0000-000000000002')),
  2, 'the payroll office sees both employees');

-- The gate is the permission itself, not the role: drop it and the rows go.
reset role;
delete from public.user_permissions
 where profile_id = '52520000-0000-0000-0000-000000000002'
   and permission_key = 'worker.payroll.view';
set local request.jwt.claims = '{"sub":"52520000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::integer from public.v_worker_due
    where employee_id in ('e5200000-0000-0000-0000-000000000001',
                          'e5200000-0000-0000-0000-000000000002')),
  0, 'removing the payroll permission hides the rows again');

-- بوابة الصنايعي (rpc_my_pay) بتقرأ من نفس العرض تحت صلاحية المالك: لازم تلاقي
-- صف صاحب الحساب، وإلا الأجر يرجع null ويقع حساب الصنايعي.
reset role;
set local request.jwt.claims = '{"sub":"52520000-0000-0000-0000-000000000003","role":"authenticated"}';
set local role authenticated;

select ok(
  (public.rpc_my_pay() ->> 'due_total') is not null,
  'a worker still gets their own pay through rpc_my_pay');

select * from finish();
rollback;
