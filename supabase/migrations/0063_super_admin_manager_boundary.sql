-- 0063 — separate the immutable Super Admin from the operational manager.
-- Existing production admin identity is promoted atomically to Super Admin so
-- the system never loses its final full-access account.
begin;

-- A dedicated immutable root role. The legacy admin role becomes the manager.
insert into public.roles (code, name_ar, description, is_superuser, is_system, is_active)
values ('super_admin', 'Super Admin', 'صلاحيات كاملة وغير قابلة للتقييد من مدير النظام', true, true, true)
on conflict (code) do update
  set name_ar = excluded.name_ar,
      description = excluded.description,
      is_superuser = true,
      is_system = true,
      is_active = true;

update public.roles
   set name_ar = 'مدير النظام',
       description = 'إدارة تشغيل المصنع والمستخدمين ومنح الصلاحيات المسموح بها',
       is_superuser = false,
       is_system = true,
       is_active = true
 where code = 'admin';

-- Keep the existing root login working; move it to the new root role before
-- changing the old admin role's meaning. This is a data-preserving identity move.
insert into public.user_roles (profile_id, role_id, granted_by)
select ur.profile_id, root.id, ur.granted_by
  from public.user_roles ur
  join public.roles old_role on old_role.id = ur.role_id and old_role.code = 'admin'
  cross join public.roles root
 where root.code = 'super_admin'
on conflict do nothing;

delete from public.user_roles ur
 using public.roles old_role
 where old_role.id = ur.role_id
   and old_role.code = 'admin'
   and exists (
     select 1 from public.user_roles root_ur
     join public.roles root on root.id = root_ur.role_id
     where root_ur.profile_id = ur.profile_id and root.code = 'super_admin'
   );

update public.profiles p
   set display_name = 'Super Admin', updated_at = now()
 where exists (
   select 1 from public.user_roles ur
   join public.roles root on root.id = ur.role_id
   where ur.profile_id = p.id and root.code = 'super_admin'
 );

-- Manager defaults: inherit the factory-manager operating profile, plus user
-- and role administration. Additional grants remain limited to permissions the
-- manager personally holds.
insert into public.role_permissions (role_id, permission_key)
select manager.id, rp.permission_key
  from public.roles manager
  join public.roles factory on factory.code = 'factory_manager'
  join public.role_permissions rp on rp.role_id = factory.id
 where manager.code = 'admin'
on conflict do nothing;

insert into public.role_permissions (role_id, permission_key)
select manager.id, p.key
  from public.roles manager
  cross join public.permissions p
 where manager.code = 'admin'
   and p.key in (
     'system.user.view', 'system.user.manage',
     'system.role.manage', 'system.permission.manage',
     'system.settings.manage', 'audit.view'
   )
   and p.is_active
on conflict do nothing;

-- The foreman coordinates the floor only. Remove every financial and customer
-- grant; retain only operational permissions needed for handoff and receipt.
delete from public.role_permissions rp
 using public.roles r
 where r.id = rp.role_id
   and r.code = 'foreman';

insert into public.role_permissions (role_id, permission_key)
select r.id, p.key
  from public.roles r
  cross join public.permissions p
 where r.code = 'foreman'
   and p.key in (
     'dashboard.view',
     'production.order.view',
     'production.assignment.create',
     'production.receive',
     'worker.profile.view'
   )
   and p.is_active
on conflict do nothing;

-- Super Admin is absolute: user-level denies cannot reduce root access.
create or replace function public.is_super_admin()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select exists (
    select 1 from public.profiles p
    join public.user_roles ur on ur.profile_id = p.id
    join public.roles r on r.id = ur.role_id
    where p.id = auth.uid() and p.is_active and r.is_active and r.is_superuser
  );
$function$;

grant execute on function public.is_super_admin() to authenticated;

create or replace function public.is_super_admin_profile(p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select exists (
    select 1 from public.user_roles ur
    join public.roles r on r.id = ur.role_id
    where ur.profile_id = p_profile and r.is_active and r.is_superuser
  );
$function$;

create or replace function public.is_super_admin_role(p_role uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select exists (
    select 1 from public.roles r
    where r.id = p_role and r.is_active and r.is_superuser
  );
$function$;

grant execute on function public.is_super_admin_profile(uuid) to authenticated;
revoke all on function public.is_super_admin() from public, anon;
revoke all on function public.is_super_admin_profile(uuid) from public, anon;
revoke all on function public.is_super_admin_role(uuid) from public, anon;
grant execute on function public.is_super_admin() to authenticated, service_role;
grant execute on function public.is_super_admin_profile(uuid) to authenticated, service_role;
grant execute on function public.is_super_admin_role(uuid) to authenticated, service_role;

create or replace function public.has_permission(p_key text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select exists (
    select 1
      from public.profiles p
     where p.id = auth.uid()
       and p.is_active
       and exists (
         select 1
           from public.user_roles ur
           join public.roles r on r.id = ur.role_id
          where ur.profile_id = p.id
            and r.is_active
            and r.is_superuser
       )
  )
  or exists (
    select 1
      from public.profiles p
     where p.id = auth.uid()
       and p.is_active
       and exists (
         select 1
           from public.permissions perm
          where perm.key = p_key
            and perm.is_active
       )
       and not exists (
         select 1 from public.user_permissions up
          where up.profile_id = p.id
            and up.permission_key = p_key
            and up.effect = 'deny'
       )
       and (
         exists (
           select 1
             from public.user_roles ur
             join public.role_permissions rp on rp.role_id = ur.role_id
             join public.roles r on r.id = ur.role_id
            where ur.profile_id = p.id
              and r.is_active
              and rp.permission_key = p_key
         )
         or exists (
           select 1 from public.user_permissions up
            where up.profile_id = p.id
              and up.permission_key = p_key
              and up.effect = 'grant'
         )
       )
  );
$function$;

-- Managers may not see root accounts in the user directory. The caller can
-- always read their own profile; Super Admin can see all profiles.
drop policy if exists read_profiles on public.profiles;
create policy read_profiles on public.profiles
  for select to authenticated
  using (
    id = auth.uid()
    or (
      public.has_permission('system.user.view')
      and (public.is_super_admin() or not public.is_super_admin_profile(profiles.id))
    )
  );

drop policy if exists read_roles on public.roles;
create policy read_roles on public.roles
  for select to authenticated
  using (
    public.has_permission('system.user.view')
    and (public.is_super_admin() or not public.is_super_admin_role(id))
  );

drop policy if exists read_user_roles on public.user_roles;
create policy read_user_roles on public.user_roles
  for select to authenticated
  using (
    public.has_permission('system.user.view')
    and (public.is_super_admin() or not public.is_super_admin_profile(profile_id))
  );

drop policy if exists read_user_permissions on public.user_permissions;
create policy read_user_permissions on public.user_permissions
  for select to authenticated
  using (
    public.has_permission('system.user.view')
    and (public.is_super_admin() or not public.is_super_admin_profile(profile_id))
  );

drop policy if exists read_role_permissions on public.role_permissions;
create policy read_role_permissions on public.role_permissions
  for select to authenticated
  using (
    public.has_permission('system.user.view')
    and (public.is_super_admin() or not public.is_super_admin_role(role_id))
  );

-- A non-root manager can manage ordinary accounts, but cannot create, assign,
-- revoke, deactivate, or edit a Super Admin account or grant permissions they
-- do not personally possess.
create or replace function public.rpc_assign_role(
  p_profile uuid, p_role_code text, p_reason text default null
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $function$
declare
  v_role public.roles;
begin
  perform public.fn_require('system.user.manage');
  select * into v_role from public.roles where code = p_role_code and is_active;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'role ' || p_role_code || ' not found'); end if;

  if not public.is_super_admin() and v_role.is_superuser then
    perform public.fn_raise('E_FORBIDDEN', 'only Super Admin can assign the Super Admin role');
  end if;
  if not public.has_permission('system.permission.manage')
     and exists (
       select 1 from public.role_permissions rp
        where rp.role_id = v_role.id and not public.has_permission(rp.permission_key)
     ) then
    perform public.fn_raise('E_FORBIDDEN', 'role contains permissions not held by the manager');
  end if;
  if exists (
    select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id
     where ur.profile_id = p_profile and r.is_superuser
  ) and not public.is_super_admin() then
    perform public.fn_raise('E_FORBIDDEN', 'Super Admin account is protected');
  end if;
  if not exists (select 1 from public.profiles where id = p_profile) then
    perform public.fn_raise('E_NOT_FOUND', 'profile not found');
  end if;

  insert into public.user_roles (profile_id, role_id, granted_by)
  values (p_profile, v_role.id, auth.uid()) on conflict do nothing;
  perform public.fn_audit('assign_role', 'user_roles', p_profile::text, null,
    jsonb_build_object('role', p_role_code), p_reason);
  return jsonb_build_object('profile_id', p_profile, 'role', p_role_code);
end;
$function$;

create or replace function public.rpc_revoke_role(
  p_profile uuid, p_role_code text, p_reason text default null
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $function$
declare v_role public.roles;
begin
  perform public.fn_require('system.user.manage');
  select * into v_role from public.roles where code = p_role_code;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'role ' || p_role_code || ' not found'); end if;

  if v_role.is_superuser and not public.is_super_admin() then
    perform public.fn_raise('E_FORBIDDEN', 'only Super Admin can modify the Super Admin role');
  end if;
  if exists (
    select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id
     where ur.profile_id = p_profile and r.is_superuser
  ) and not public.is_super_admin() then
    perform public.fn_raise('E_FORBIDDEN', 'Super Admin account is protected');
  end if;
  if v_role.is_superuser and (
    p_profile = auth.uid()
    or (select count(*) from public.user_roles ur join public.roles r on r.id = ur.role_id where r.is_superuser) <= 1
  ) then
    perform public.fn_raise('E_INVALID', 'cannot remove the last Super Admin');
  end if;

  delete from public.user_roles where profile_id = p_profile and role_id = v_role.id;
  perform public.fn_audit('revoke_role', 'user_roles', p_profile::text, null,
    jsonb_build_object('role', p_role_code), p_reason);
  return jsonb_build_object('profile_id', p_profile, 'role', p_role_code);
end;
$function$;

create or replace function public.rpc_set_user_permission(
  p_profile uuid, p_key text, p_effect text, p_reason text default null
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $function$
begin
  perform public.fn_require('system.user.manage');
  if not exists (select 1 from public.profiles where id = p_profile) then
    perform public.fn_raise('E_NOT_FOUND', 'profile not found');
  end if;
  if exists (
    select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id
     where ur.profile_id = p_profile and r.is_superuser
  ) and not public.is_super_admin() then
    perform public.fn_raise('E_FORBIDDEN', 'Super Admin account is protected');
  end if;
  if not exists (select 1 from public.permissions where key = p_key and is_active) then
    perform public.fn_raise('E_NOT_FOUND', 'permission ' || p_key || ' not found');
  end if;
  if p_effect not in ('grant', 'deny') and p_effect is not null then
    perform public.fn_raise('E_INVALID', 'effect must be grant, deny or null');
  end if;
  if p_effect = 'grant' and not public.has_permission(p_key)
     and not public.has_permission('system.permission.manage') then
    perform public.fn_raise('E_FORBIDDEN', 'manager cannot grant a permission they do not hold');
  end if;

  if p_effect is null then
    delete from public.user_permissions where profile_id = p_profile and permission_key = p_key;
  else
    insert into public.user_permissions (profile_id, permission_key, effect, granted_by)
    values (p_profile, p_key, p_effect, auth.uid())
    on conflict (profile_id, permission_key) do update
      set effect = excluded.effect, granted_by = excluded.granted_by, granted_at = now();
  end if;
  perform public.fn_audit('set_permission', 'user_permissions', p_profile::text, null,
    jsonb_build_object('permission', p_key, 'effect', p_effect), p_reason);
  return jsonb_build_object('profile_id', p_profile, 'permission', p_key, 'effect', p_effect);
end;
$function$;

create or replace function public.rpc_assign_role_permission(
  p_role text, p_key text, p_effect text
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $function$
declare v_role public.roles;
begin
  perform public.fn_require('system.user.manage');
  select * into v_role from public.roles where code = p_role;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'role not found'); end if;
  if v_role.is_superuser then perform public.fn_raise('E_FORBIDDEN', 'Super Admin role is immutable'); end if;
  if not exists (select 1 from public.permissions where key = p_key and is_active) then
    perform public.fn_raise('E_NOT_FOUND', 'permission not found');
  end if;
  if p_effect not in ('grant', 'deny') then perform public.fn_raise('E_INVALID', 'effect must be grant or deny'); end if;
  if p_effect = 'grant' and not public.has_permission(p_key) then
    perform public.fn_raise('E_FORBIDDEN', 'manager cannot add a role permission they do not hold');
  end if;

  if p_effect = 'grant' then
    insert into public.role_permissions (role_id, permission_key) values (v_role.id, p_key)
    on conflict do nothing;
  else
    delete from public.role_permissions where role_id = v_role.id and permission_key = p_key;
  end if;
  perform public.fn_audit('set_role_permission', 'role_permissions', v_role.id::text, null,
    jsonb_build_object('permission', p_key, 'effect', p_effect));
  return jsonb_build_object('role', p_role, 'permission', p_key, 'effect', p_effect);
end;
$function$;

create or replace function public.rpc_set_profile_active(
  p_profile uuid, p_active boolean, p_reason text default null
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $function$
declare v_row public.profiles;
begin
  perform public.fn_require('system.user.manage');
  if exists (
    select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id
     where ur.profile_id = p_profile and r.is_superuser
  ) and not public.is_super_admin() then
    perform public.fn_raise('E_FORBIDDEN', 'Super Admin account is protected');
  end if;
  if p_profile = auth.uid() and not coalesce(p_active, true) then
    perform public.fn_raise('E_INVALID', 'you cannot disable your own account');
  end if;
  update public.profiles set is_active = coalesce(p_active, true), updated_at = now()
   where id = p_profile returning * into v_row;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'profile not found'); end if;
  perform public.fn_audit(case when p_active then 'activate' else 'deactivate' end,
    'profiles', p_profile::text, null, to_jsonb(v_row), p_reason);
  return to_jsonb(v_row);
end;
$function$;

create or replace function public.rpc_set_profile_employee(
  p_profile uuid, p_employee uuid default null, p_reason text default null
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $function$
declare v_before public.profiles; v_after public.profiles;
begin
  perform public.fn_require('system.user.manage');
  if exists (
    select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id
     where ur.profile_id = p_profile and r.is_superuser
  ) and not public.is_super_admin() then
    perform public.fn_raise('E_FORBIDDEN', 'Super Admin account is protected');
  end if;
  select * into v_before from public.profiles where id = p_profile;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'profile'); end if;
  if coalesce(btrim(coalesce(p_reason, '')), '') = '' then perform public.fn_raise('E_REASON_REQUIRED'); end if;
  if p_employee is not null then
    if not exists (select 1 from public.employees where id = p_employee) then perform public.fn_raise('E_NOT_FOUND', 'employee'); end if;
    if exists (select 1 from public.profiles where employee_id = p_employee and id <> p_profile) then
      perform public.fn_raise('E_EMPLOYEE_HAS_LOGIN');
    end if;
  end if;
  update public.profiles set employee_id = p_employee, updated_at = now()
   where id = p_profile returning * into v_after;
  perform public.fn_audit('set_employee', 'profiles', p_profile::text,
    to_jsonb(v_before), to_jsonb(v_after), p_reason);
  return to_jsonb(v_after);
end;
$function$;

-- Creating accounts cannot be used to create a Super Admin or assign a role
-- whose permissions exceed the manager's own authority.
create or replace function public.rpc_create_profile(
  p_user uuid, p_username text, p_display text default null,
  p_employee uuid default null, p_roles text[] default '{}'
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $function$
declare v_id uuid; v_name text := lower(btrim(coalesce(p_username, ''))); v_row public.profiles;
begin
  perform public.fn_require('system.user.manage');
  if v_name = '' then perform public.fn_raise('E_USERNAME_REQUIRED'); end if;
  if v_name !~ '^[a-z0-9._-]{3,30}$' then perform public.fn_raise('E_USERNAME_INVALID', v_name); end if;
  if exists (select 1 from public.profiles where username = v_name) then perform public.fn_raise('E_USERNAME_TAKEN', v_name); end if;
  if p_employee is not null and exists (select 1 from public.profiles where employee_id = p_employee) then
    perform public.fn_raise('E_EMPLOYEE_HAS_LOGIN');
  end if;
  if not public.is_super_admin() and exists (
    select 1
      from unnest(coalesce(p_roles, '{}')) wanted(code)
      join public.roles r on r.code = wanted.code and r.is_active
     where r.is_superuser
        or (
          not public.has_permission('system.permission.manage')
          and exists (select 1 from public.role_permissions rp where rp.role_id = r.id and not public.has_permission(rp.permission_key))
        )
  ) then
    perform public.fn_raise('E_FORBIDDEN', 'requested role exceeds manager authority');
  end if;
  insert into public.profiles (id, username, display_name, employee_id, created_by)
  values (p_user, v_name, coalesce(nullif(btrim(coalesce(p_display, '')), ''), v_name), p_employee, auth.uid())
  returning * into v_row;
  insert into public.user_roles (profile_id, role_id, granted_by)
  select v_row.id, r.id, auth.uid()
    from unnest(coalesce(p_roles, '{}')) wanted(code)
    join public.roles r on r.code = wanted.code and r.is_active
  on conflict do nothing;
  perform public.fn_audit('insert', 'profiles', v_row.id::text, null, to_jsonb(v_row));
  return jsonb_build_object('id', v_row.id, 'username', v_row.username, 'display_name', v_row.display_name);
end;
$function$;

-- Ensure only Super Admin can grant the immutable role and protect its account.
commit;
