-- 0106 — restore the dedicated Super Admin role in production data.
--
-- Production drift: the is_super_admin* functions from 0063 exist, but the
-- super_admin role row (and its assignment) is missing, so no profile is a
-- superuser. factory_manager (مدير المصنع / صاحب المصنع) is a separate
-- operational role and stays untouched. This migration only restores the
-- root role and grants it to profiles that still hold the legacy admin role.
-- Existing admin assignments are kept so manager flows keep working; the
-- superuser flag is what grants root authority.

begin;

insert into public.roles (code, name_ar, description, is_superuser, is_system, is_active)
values ('super_admin', 'Super Admin', 'صلاحيات كاملة وغير قابلة للتقييد من مدير النظام', true, true, true)
on conflict (code) do update
  set name_ar = excluded.name_ar,
      description = excluded.description,
      is_superuser = true,
      is_system = true,
      is_active = true;

-- The legacy admin role stays a normal manager role, never a superuser.
update public.roles
   set is_superuser = false
 where code = 'admin';

-- Restore root assignments for whoever currently carries the legacy admin
-- role (on a fresh database 0063 already moved the root login, so this
-- selects nobody and changes nothing).
insert into public.user_roles (profile_id, role_id, granted_by)
select ur.profile_id, root.id, ur.granted_by
  from public.user_roles ur
  join public.roles old_role on old_role.id = ur.role_id and old_role.code = 'admin'
  cross join public.roles root
 where root.code = 'super_admin'
on conflict do nothing;

commit;
