-- v_ui_users, employee linking, and the label size guard.
--
-- The users screen reads one view instead of four tables, and an administrator
-- links an account to an employee card through an RPC that insists on a reason
-- and refuses an employee who already has a login. The label sheet reads
-- label_settings at print time, so its bounds are the only thing standing
-- between a typo and a label printed off the edge of the paper.
--
-- Every guard raises through fn_raise, so refusals are asserted with throws_ok
-- (matching the message, which is the code when no message is passed).
begin;
select plan(33);

-- ---------------------------------------------------------------- fixtures
insert into auth.users (id, email)
values ('77777777-7777-7777-7777-777777777777', 'tst_usr_admin@local'),
       ('88888888-8888-8888-8888-888888888888', 'tst_usr_clerk@local'),
       ('99999999-9999-9999-9999-999999999999', 'tst_usr_dup@local')
on conflict (id) do nothing;

insert into public.employees (code, full_name, craft_stages, status)
values ('TSTU_FREE', 'موظف حر', '{collar}', 'active'),
       ('TSTU_TAKEN', 'موظف بحساب', '{collar}', 'active'),
       ('TSTU_BAD', 'موظف للرفض', '{collar}', 'active')
on conflict (code) do nothing;

insert into public.profiles (id, username, display_name)
values ('77777777-7777-7777-7777-777777777777', 'tst_usr_admin', 'أدمن'),
       ('88888888-8888-8888-8888-888888888888', 'tst_usr_clerk', 'كاتب'),
       ('99999999-9999-9999-9999-999999999999', 'tst_usr_dup', 'مكرر')
on conflict (id) do nothing;

delete from public.user_roles where profile_id = '77777777-7777-7777-7777-777777777777';
insert into public.user_roles (profile_id, role_id)
select '77777777-7777-7777-7777-777777777777', r.id
  from public.roles r where r.code = 'super_admin'
on conflict do nothing;

-- The clerk holds one grant and one explicit deny, so the view has something
-- to report for both halves of the overrides map.
delete from public.user_roles where profile_id = '88888888-8888-8888-8888-888888888888';
insert into public.user_roles (profile_id, role_id)
select '88888888-8888-8888-8888-888888888888', r.id
  from public.roles r where r.code = 'accountant'
on conflict do nothing;

delete from public.user_permissions
 where profile_id in ('88888888-8888-8888-8888-888888888888',
                      '77777777-7777-7777-7777-777777777777');
insert into public.user_permissions (profile_id, permission_key, effect)
values ('88888888-8888-8888-8888-888888888888', 'customer.view', 'grant'),
       ('88888888-8888-8888-8888-888888888888', 'expense.reverse', 'deny')
on conflict do nothing;

-- ------------------------------------------------------------ the view
set local request.jwt.claims = '{"sub":"77777777-7777-7777-7777-777777777777","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::integer from public.v_ui_users where username = 'tst_usr_clerk'),
  1, 'each account appears once in v_ui_users');

select is(
  (select roles from public.v_ui_users where username = 'tst_usr_clerk'),
  '["accountant"]'::jsonb,
  'roles come back as codes, not ids, so the screen can translate them');

select is(
  (select overrides -> 'customer.view' from public.v_ui_users where username = 'tst_usr_clerk'),
  'true'::jsonb, 'a grant is reported as true');

select is(
  (select overrides -> 'expense.reverse' from public.v_ui_users where username = 'tst_usr_clerk'),
  'false'::jsonb, 'a deny is reported as false, so the screen can tell it from absent');

select is(
  (select overrides -> 'expense.view' from public.v_ui_users where username = 'tst_usr_clerk'),
  null::jsonb, 'a permission with no override is absent from the map');

select is(
  (select employee_name from public.v_ui_users where username = 'tst_usr_clerk'),
  null::text, 'an unlinked account reports no employee');

select is(
  (select jsonb_typeof(overrides) from public.v_ui_users where username = 'tst_usr_admin'),
  'object'::text, 'an account with no overrides still gets an object, not null');

-- The view must run as the caller. Without security_invoker it ran as its owner
-- and every signed-in account could read every profile, role and override in the
-- company; the deploy contract test caught that, and this keeps it caught.
select isnt(
  (select reloptions from pg_class where oid = 'public.v_ui_users'::regclass)::text,
  null::text, 'the view carries reloptions');

select ok(
  coalesce(array_to_string(
    (select reloptions from pg_class where oid = 'public.v_ui_users'::regclass), ',')
    like '%security_invoker=true%', false),
  'v_ui_users runs as the caller, so the policies underneath apply');

-- ---------------------------------------------------- employee linking
-- A link without a reason is rejected: the audit trail would otherwise say an
-- account moved with no explanation.
select throws_ok(
  $$ select public.rpc_set_profile_employee(
       '88888888-8888-8888-8888-888888888888',
       (select id from public.employees where code = 'TSTU_FREE'), null) $$,
  'P0001', 'E_REASON_REQUIRED', 'linking without a reason is refused');

select throws_ok(
  $$ select public.rpc_set_profile_employee(
       '88888888-8888-8888-8888-888888888888',
       '11111111-1111-1111-1111-111111111111', 'ربط بموظف مش موجود') $$,
  'P0001', 'employee', 'linking to an employee card that does not exist is refused');

select is(
  (select public.rpc_set_profile_employee(
     '88888888-8888-8888-8888-888888888888',
     (select id from public.employees where code = 'TSTU_FREE'),
     'نقل الحساب لبطاقة الموظف الصح') ->> 'employee_id'),
  (select id::text from public.employees where code = 'TSTU_FREE'),
  'linking with a reason attaches the employee card');

select is(
  (select employee_name from public.v_ui_users where username = 'tst_usr_clerk'),
  'موظف حر', 'the view shows the employee after linking');

-- A second account on the same employee card would double that worker's pay in
-- every report, so the second link is refused.
select throws_ok(
  $$ select public.rpc_set_profile_employee(
       '99999999-9999-9999-9999-999999999999',
       (select id from public.employees where code = 'TSTU_FREE'),
       'محاولة ربط تانية') $$,
  'P0001', 'E_EMPLOYEE_HAS_LOGIN',
  'an employee that already has a login cannot take a second one');

select is(
  (select count(*)::integer from public.profiles
    where employee_id = (select id from public.employees where code = 'TSTU_FREE')),
  1, 'exactly one account owns the employee card');

select is(
  (select public.rpc_set_profile_employee(
     '88888888-8888-8888-8888-888888888888', null, 'فك الربط لمراجعة البيانات')
     ->> 'employee_id'),
  null::text, 'unlinking clears the employee without a replacement');

-- ------------------------------------------------------- label settings
select is(
  (select per_row::integer from public.label_settings where id = 1),
  3, 'the label sheet starts at three labels per row');

-- A width under 20mm prints off the paper, so it must be refused before it is
-- stored, not merely disabled in the form.
select throws_ok(
  $$ select public.rpc_save_label_settings('{"label_w_mm": 5}'::jsonb) $$,
  'P0001', 'label size', 'a label width below 20mm is refused');

select is(
  (select label_w_mm from public.label_settings where id = 1)::numeric(6,2),
  50.00::numeric(6,2), 'the refused save left the stored width untouched');

select throws_ok(
  $$ select public.rpc_save_label_settings('{"per_row": 9}'::jsonb) $$,
  'P0001', 'per_row', 'more than six labels per row is refused');

select throws_ok(
  $$ select public.rpc_save_label_settings('{"barcode_height": 5}'::jsonb) $$,
  'P0001', 'barcode_height', 'a barcode shorter than 20 is refused');

select is(
  (select label_h_mm from public.label_settings where id = 1)::numeric(6,2),
  30.00::numeric(6,2), 'a refused save never changes the height either');

select is(
  (select (public.rpc_save_label_settings(
     '{"label_w_mm": 60, "label_h_mm": 40, "per_row": 2, "barcode_height": 30,
       "show_customer": false, "show_quantity": false}'::jsonb) ->> 'per_row')::integer),
  2, 'a valid save stores the new row count');

select is(
  (select label_w_mm from public.label_settings where id = 1)::numeric(6,2),
  60.00::numeric(6,2), 'a valid save stores the new width');

select is(
  (select show_customer from public.label_settings where id = 1),
  false, 'a valid save can switch a field off');

select is(
  (select show_model from public.label_settings where id = 1),
  true, 'a field left out of the patch keeps its previous value');

-- ------------------------------------------------------------- the clerk
-- The clerk is not an administrator. Everything above must be out of reach,
-- otherwise the guards are advisory.
set local request.jwt.claims = '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}';

-- security_invoker is what this asserts in practice: a clerk may see their own
-- row and nobody else's. Before 0057 the view ran as its owner and this returned
-- every account in the company.
select is(
  (select count(*)::integer from public.v_ui_users),
  1, 'a clerk reads only their own row through the view');

select is(
  (select username from public.v_ui_users),
  'tst_usr_clerk', 'the row a clerk reads is their own');

select throws_ok(
  $$ select public.rpc_save_label_settings('{"per_row": 4}'::jsonb) $$,
  'P0001', 'missing permission system.settings.manage',
  'a non-administrator cannot change the label settings');

select throws_ok(
  $$ select public.rpc_set_profile_employee(
       '99999999-9999-9999-9999-999999999999',
       (select id from public.employees where code = 'TSTU_BAD'),
       'محاولة من غير صلاحية') $$,
  'P0001', 'missing permission system.user.manage',
  'a non-administrator cannot link accounts to employees');

select is(
  (select per_row::integer from public.label_settings where id = 1),
  2, 'the refused change left the row count alone');

-- A clerk prints labels too, so the paper size has to be readable without
-- system.settings.manage; otherwise the sheet silently uses the defaults.
reset role;
set local request.jwt.claims = '{"sub":"88888888-8888-8888-8888-888888888888","role":"authenticated"}';
set local role authenticated;

select is(
  (select per_row::integer from public.label_settings where id = 1),
  2, 'a signed-in non-administrator can read the label sizes to print with');

-- audit_events is gated on audit.view, which a clerk does not hold; drop back to
-- the owning role so the assertion reads the trail rather than the policy.
reset role;
select is(
  (select count(*)::integer from public.audit_events
    where entity_type = 'profiles' and action = 'set_employee'),
  2, 'the link and the unlink both landed in the audit trail, the refused ones did not');

select * from finish();
rollback;
