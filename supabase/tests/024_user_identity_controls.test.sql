-- Username alphabet, Super Admin visibility boundary, and account deletion guard.
begin;
select plan(10);

insert into auth.users (id, email)
values ('a2000000-0000-0000-0000-000000000001', 'root-two@factory.internal'),
       ('a2000000-0000-0000-0000-000000000002', 'manager-identity@factory.internal'),
       ('a2000000-0000-0000-0000-000000000003', 'ordinary-identity@factory.internal')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name)
values ('a2000000-0000-0000-0000-000000000001', 'rootsecond', 'Root Two'),
       ('a2000000-0000-0000-0000-000000000002', 'identitymanager', 'Identity Manager'),
       ('a2000000-0000-0000-0000-000000000003', 'ordinaryworker', 'Ordinary Worker')
on conflict (id) do nothing;

insert into public.user_roles (profile_id, role_id)
select 'a2000000-0000-0000-0000-000000000001', id
from public.roles where code = 'super_admin'
on conflict do nothing;

insert into public.user_roles (profile_id, role_id)
select 'a2000000-0000-0000-0000-000000000002', id
from public.roles where code = 'admin'
on conflict do nothing;

insert into public.user_roles (profile_id, role_id)
select 'a2000000-0000-0000-0000-000000000003', id
from public.roles where code = 'worker'
on conflict do nothing;

-- The canonical root sees its own identity and never another Super Admin.
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::integer from public.v_ui_users where username = 'admin'),
  1, 'Super Admin can see its own profile');
select is(
  (select count(*)::integer from public.v_ui_users where username = 'rootsecond'),
  0, 'Super Admin cannot see another Super Admin profile');
select is(
  (select count(*)::integer from public.user_roles where profile_id = '11111111-1111-1111-1111-111111111111'),
  1, 'Super Admin can still read its own role assignment');

select throws_ok(
  $$ select public.rpc_create_profile(
       'a2000000-0000-0000-0000-000000000099', 'm.mahmoud', 'Invalid', null, '{}'
     ) $$,
  'P0001', 'm.mahmoud', 'username RPC rejects punctuation');

select throws_ok(
  $$ select public.rpc_prepare_user_deletion(
       '11111111-1111-1111-1111-111111111111', 'self-delete test'
     ) $$,
  'P0001', 'E_CANNOT_DELETE_SELF', 'a user cannot delete their own login');

select is(
  (select (public.rpc_prepare_user_deletion(
    'a2000000-0000-0000-0000-000000000001',
    'remove duplicate root identity'
  ) ->> 'is_super_admin')::boolean),
  true, 'root can authorize deletion of a duplicate Super Admin identity');

reset role;
set local request.jwt.claims = '{"sub":"a2000000-0000-0000-0000-000000000001","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  $q$ select public.rpc_prepare_user_deletion(
       '11111111-1111-1111-1111-111111111111', 'noncanonical root delete attempt'
     ) $q$,
  'P0001', 'Super Admin account is protected',
  'a second Super Admin cannot delete the canonical owner account');

reset role;
set local request.jwt.claims = '{"sub":"a2000000-0000-0000-0000-000000000002","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::integer from public.v_ui_users where username = 'rootsecond'),
  0, 'manager cannot see a Super Admin profile');
select throws_ok(
  $$ select public.rpc_prepare_user_deletion(
       'a2000000-0000-0000-0000-000000000001', 'manager delete attempt'
     ) $$,
  'P0001', 'Super Admin account is protected', 'manager cannot authorize deletion of Super Admin');

select is(
  (select count(*)::integer from public.v_ui_users where username = 'ordinaryworker'),
  1, 'manager can still see ordinary user accounts');

select * from finish();
rollback;
