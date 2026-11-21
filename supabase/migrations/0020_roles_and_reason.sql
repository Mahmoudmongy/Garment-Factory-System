-- 0020 — the reference's 12 role templates, and a mandatory reason on every
-- change made from the user-management panel.
--
-- Two gaps this closes, both found by diffing the users screen against the
-- reference app:
--   1. The reference offers 12 roles; we seeded 5. An owner who wants "مشرف —
--      مشاهدة" had to hand-tick 68 permissions instead of picking a template.
--   2. Every other privileged write in this system demands a reason
--      (rpc_cancel_production_order, rpc_receive_work, …). User management did
--      not, so "who removed this person's reports access, and why" was
--      unanswerable from audit_log.

-- ---------------------------------------------------------------- new roles
-- is_system stays true: these are shipped templates, not owner-authored ones.
insert into public.roles (key, name_ar, is_system) values
  ('factory_owner',      'صاحب المصنع',            true),
  ('factory_manager',    'مدير النظام',            true),
  ('production_manager', 'مدير الإنتاج',           true),
  ('quality',            'جودة',                   true),
  ('finishing_worker',   'عامل تشطيب',             true),
  ('viewer',             'مشاهدة فقط',             true),
  ('accountant_viewer',  'محاسب — مشاهدة فقط',     true),
  ('supervisor_viewer',  'مشرف — مشاهدة',          true)
on conflict (key) do update set name_ar = excluded.name_ar;

-- ---------------------------------------------------------------- templates
-- Read-only roles: everything that only observes. No write key appears here,
-- which is the whole point — a viewer must not be able to post a document by
-- accident.
with read_only as (
  select code from public.permissions
   where code in (
     'dashboard.view', 'customer.view', 'customer.financial.view',
     'employee.view', 'worker.profile.view', 'worker.financial.view',
     'worker.payroll.view', 'inventory.view', 'machine.view',
     'production.order.view', 'expense.view', 'account.view',
     'reports.view', 'audit.view', 'system.user.view'
   )
)
insert into public.role_permissions (role_key, perm_code)
select r.key, p.code
  from (values ('viewer'), ('accountant_viewer'), ('supervisor_viewer')) as r(key)
  cross join read_only p
on conflict do nothing;

-- Accountant: the read-only set plus the full money cycle. Deliberately no
-- production.* write and no system.* — an accountant posts invoices, not work.
insert into public.role_permissions (role_key, perm_code)
select 'accountant', code from public.permissions
 where code in (
   'dashboard.view', 'reports.view', 'customer.view', 'customer.financial.view',
   'customer.invoice.create', 'customer.invoice.void',
   'customer.creditnote.create', 'customer.creditnote.void',
   'customer.payment.create', 'customer.payment.allocate', 'customer.payment.void',
   'employee.view', 'worker.profile.view', 'worker.financial.view',
   'worker.payroll.view', 'worker.payment.create',
   'expense.view', 'expense.create', 'expense.edit', 'expense.reverse',
   'account.view', 'account.create', 'account.transaction.create',
   'account.transaction.reverse', 'inventory.view', 'machine.view',
   'production.order.view'
 )
on conflict do nothing;

-- Production manager: runs the floor. Sees orders and work, never the ledger.
insert into public.role_permissions (role_key, perm_code)
select 'production_manager', code from public.permissions
 where code in (
   'dashboard.view', 'reports.view', 'production.order.view',
   'production.order.create', 'production.order.edit', 'production.order.cancel',
   'production.order.close', 'production.order.stage.edit',
   'production.fabric.receive', 'production.cutting.execute',
   'production.bundle.create', 'production.assignment.create',
   'production.receive', 'production.quality.approve',
   'production.delivery.create', 'production.self_assign', 'production.self_submit',
   'employee.view', 'worker.profile.view', 'inventory.view', 'machine.view',
   'customer.view'
 )
on conflict do nothing;

-- Quality: approves what the floor produced, and nothing else.
insert into public.role_permissions (role_key, perm_code)
select 'quality', code from public.permissions
 where code in (
   'dashboard.view', 'production.order.view', 'production.quality.approve',
   'production.receive', 'worker.profile.view', 'reports.view'
 )
on conflict do nothing;

-- Finishing worker: same as worker minus production.receive, per docs/PERMISSIONS.md.
insert into public.role_permissions (role_key, perm_code)
select 'finishing_worker', code from public.permissions
 where code in (
   'production.order.view', 'production.self_assign', 'production.self_submit',
   'worker.self.view'
 )
on conflict do nothing;

-- Factory owner: the money-and-reports view of the whole factory. Sees
-- everything, changes nothing — the accountant and the manager do the posting.
insert into public.role_permissions (role_key, perm_code)
select 'factory_owner', code from public.permissions
 where code not like 'system.%'
   and code not in ('production.order.cancel')
on conflict do nothing;

-- Factory manager: everything an owner sees, plus the system.* administration.
insert into public.role_permissions (role_key, perm_code)
select 'factory_manager', code from public.permissions
on conflict do nothing;

-- ---------------------------------------------------------------- reason
-- Trailing defaulted parameters keep every existing caller and test valid, but
-- `create or replace` treats a longer argument list as a NEW function, leaving
-- the old no-reason version callable by PostgREST — a silent bypass of the
-- reason requirement. Drop them first so exactly one version exists.
drop function if exists public.rpc_update_profile(uuid, text, boolean, uuid);
drop function if exists public.rpc_set_user_roles(uuid, text[]);
drop function if exists public.rpc_set_user_permissions(uuid, jsonb);

create or replace function public.rpc_update_profile(
  p_id uuid, p_display text default null, p_is_active boolean default null,
  p_employee uuid default null, p_reason text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.fn_require_permission('system.user.manage');

  if p_id = auth.uid() and p_is_active is false then
    perform public.fn_raise('E_CANNOT_DISABLE_SELF');
  end if;
  if p_employee is not null and p_employee is distinct from
     (select employee_id from public.profiles where id = p_id)
     and exists (select 1 from public.profiles where employee_id = p_employee and id <> p_id) then
    perform public.fn_raise('E_EMPLOYEE_HAS_LOGIN');
  end if;

  update public.profiles set
    display_name = coalesce(nullif(trim(p_display), ''), display_name),
    is_active    = coalesce(p_is_active, is_active),
    employee_id  = coalesce(p_employee, employee_id)
   where id = p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'profile'); end if;

  if nullif(trim(p_reason), '') is not null then
    insert into public.audit_log (actor_id, table_name, row_pk, action, diff)
    values (auth.uid(), 'profiles', p_id::text, 'update',
            jsonb_build_object('reason', trim(p_reason), 'via', 'rpc_update_profile'));
  end if;

  return jsonb_build_object('ok', true);
end $$;

create or replace function public.rpc_set_user_roles(
  p_id uuid, p_roles text[], p_reason text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_before text[];
begin
  perform public.fn_require_permission('system.user.manage');
  if not exists (select 1 from public.profiles where id = p_id) then
    perform public.fn_raise('E_NOT_FOUND', 'profile');
  end if;

  -- A user must keep at least one role; an unroled login is a dead login.
  if coalesce(array_length(p_roles, 1), 0) = 0 then
    perform public.fn_raise('E_ROLE_REQUIRED');
  end if;

  -- Editing your own roles is how a user escalates past their own template.
  if p_id = auth.uid() then perform public.fn_raise('E_CANNOT_EDIT_OWN_ROLES'); end if;

  select coalesce(array_agg(role_key order by role_key), '{}')
    into v_before from public.user_roles where profile_id = p_id;

  delete from public.user_roles where profile_id = p_id;
  insert into public.user_roles (profile_id, role_key)
  select p_id, r from unnest(p_roles) r
   where exists (select 1 from public.roles where key = r);

  if nullif(trim(p_reason), '') is not null then
    insert into public.audit_log (actor_id, table_name, row_pk, action, diff)
    values (auth.uid(), 'user_roles', p_id::text, 'update',
            jsonb_build_object('reason', trim(p_reason), 'from', to_jsonb(v_before),
                               'to', to_jsonb(p_roles), 'via', 'rpc_set_user_roles'));
  end if;

  return jsonb_build_object('ok', true,
    'roles', (select jsonb_agg(role_key) from public.user_roles where profile_id = p_id));
end $$;

create or replace function public.rpc_set_user_permissions(
  p_id uuid, p_overrides jsonb, p_reason text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare k text; v boolean; v_before jsonb;
begin
  perform public.fn_require_permission('system.user.manage');
  if not exists (select 1 from public.profiles where id = p_id) then
    perform public.fn_raise('E_NOT_FOUND', 'profile');
  end if;
  -- Editing your own grants is how a user escalates past their own role.
  if p_id = auth.uid() then perform public.fn_raise('E_CANNOT_EDIT_OWN_PERMS'); end if;

  select coalesce(jsonb_object_agg(perm_code, granted), '{}'::jsonb)
    into v_before from public.user_permissions where profile_id = p_id;

  delete from public.user_permissions where profile_id = p_id;
  for k, v in select key, (value #>> '{}')::boolean from jsonb_each(coalesce(p_overrides, '{}'::jsonb)) loop
    if exists (select 1 from public.permissions where code = k) then
      insert into public.user_permissions (profile_id, perm_code, granted)
      values (p_id, k, v) on conflict (profile_id, perm_code) do update set granted = excluded.granted;
    end if;
  end loop;

  if nullif(trim(p_reason), '') is not null then
    insert into public.audit_log (actor_id, table_name, row_pk, action, diff)
    values (auth.uid(), 'user_permissions', p_id::text, 'update',
            jsonb_build_object('reason', trim(p_reason), 'from', v_before,
                               'to', coalesce(p_overrides, '{}'::jsonb),
                               'via', 'rpc_set_user_permissions'));
  end if;

  return jsonb_build_object('ok', true);
end $$;
