-- 0065 — username alphabet, deletion workflow, and strict Super Admin privacy.
begin;

-- Username writes are restricted by rpc_create_profile and the Auth Edge Function.
-- Direct profile writes remain unavailable to authenticated clients by RLS.

create or replace function public.rpc_create_profile(
  p_user uuid, p_username text, p_display text default null,
  p_employee uuid default null, p_roles text[] default '{}'
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_name text := lower(btrim(coalesce(p_username, '')));
  v_row public.profiles;
begin
  perform public.fn_require('system.user.manage');
  if v_name = '' then perform public.fn_raise('E_USERNAME_REQUIRED'); end if;
  if v_name !~ '^[a-z]{3,30}$' then perform public.fn_raise('E_USERNAME_INVALID', v_name); end if;
  if exists (select 1 from public.profiles where username = v_name) then
    perform public.fn_raise('E_USERNAME_TAKEN', v_name);
  end if;
  if p_employee is not null and exists (
    select 1 from public.profiles where employee_id = p_employee
  ) then
    perform public.fn_raise('E_EMPLOYEE_HAS_LOGIN');
  end if;
  if not public.is_super_admin() and exists (
    select 1
      from unnest(coalesce(p_roles, '{}')) wanted(code)
      join public.roles r on r.code = wanted.code and r.is_active
     where r.is_superuser
        or (
          not public.has_permission('system.permission.manage')
          and exists (
            select 1 from public.role_permissions rp
            where rp.role_id = r.id and not public.has_permission(rp.permission_key)
          )
        )
  ) then
    perform public.fn_raise('E_FORBIDDEN', 'requested role exceeds manager authority');
  end if;

  insert into public.profiles (id, username, display_name, employee_id, created_by)
  values (
    p_user, v_name,
    coalesce(nullif(btrim(coalesce(p_display, '')), ''), v_name),
    p_employee, auth.uid()
  )
  returning * into v_row;

  insert into public.user_roles (profile_id, role_id, granted_by)
  select v_row.id, r.id, auth.uid()
    from unnest(coalesce(p_roles, '{}')) wanted(code)
    join public.roles r on r.code = wanted.code and r.is_active
  on conflict do nothing;

  perform public.fn_audit('insert', 'profiles', v_row.id::text, null, to_jsonb(v_row));
  return jsonb_build_object('id', v_row.id, 'username', v_row.username,
                            'display_name', v_row.display_name);
end;
$function$;

revoke all on function public.rpc_create_profile(uuid,text,text,uuid,text[]) from public;
grant execute on function public.rpc_create_profile(uuid,text,text,uuid,text[]) to authenticated;

-- A Super Admin profile/role is readable only by its own identity, never by
-- another administrator (including another Super Admin).
drop policy if exists read_profiles on public.profiles;
create policy read_profiles on public.profiles
  for select to authenticated
  using (
    id = auth.uid()
    or (
      public.has_permission('system.user.view')
      and not public.is_super_admin_profile(profiles.id)
    )
  );

drop policy if exists read_roles on public.roles;
create policy read_roles on public.roles
  for select to authenticated
  using (
    public.has_permission('system.user.view')
    and (
      not public.is_super_admin_role(id)
      or exists (
        select 1 from public.user_roles mine
        where mine.role_id = roles.id and mine.profile_id = auth.uid()
      )
    )
  );

drop policy if exists read_user_roles on public.user_roles;
create policy read_user_roles on public.user_roles
  for select to authenticated
  using (
    profile_id = auth.uid()
    or (
      public.has_permission('system.user.view')
      and not public.is_super_admin_profile(profile_id)
    )
  );

drop policy if exists read_user_permissions on public.user_permissions;
create policy read_user_permissions on public.user_permissions
  for select to authenticated
  using (
    profile_id = auth.uid()
    or (
      public.has_permission('system.user.view')
      and not public.is_super_admin_profile(profile_id)
    )
  );

drop policy if exists read_role_permissions on public.role_permissions;
create policy read_role_permissions on public.role_permissions
  for select to authenticated
  using (
    public.has_permission('system.user.view')
    and (
      not public.is_super_admin_role(role_id)
      or exists (
        select 1 from public.user_roles mine
        where mine.role_id = role_permissions.role_id
          and mine.profile_id = auth.uid()
      )
    )
  );

-- Guard and audit the target before the Edge Function removes its Auth identity.
create or replace function public.rpc_prepare_user_deletion(
  p_profile uuid, p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_profile public.profiles;
  v_is_super boolean;
begin
  perform public.fn_require('system.user.manage');
  if coalesce(btrim(coalesce(p_reason, '')), '') = '' then
    perform public.fn_raise('E_REASON_REQUIRED');
  end if;
  if p_profile = auth.uid() then
    perform public.fn_raise('E_CANNOT_DELETE_SELF');
  end if;

  select * into v_profile from public.profiles where id = p_profile;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'profile'); end if;

  v_is_super := public.is_super_admin_profile(p_profile);
  if v_is_super and not (
    public.is_super_admin()
    and exists (
      select 1 from public.profiles caller
      where caller.id = auth.uid() and caller.username = 'admin'
    )
  ) then
    perform public.fn_raise('E_FORBIDDEN', 'Super Admin account is protected');
  end if;
  if v_is_super and (
    select count(*) from public.user_roles ur
    join public.roles r on r.id = ur.role_id
    where r.is_superuser and r.is_active
  ) <= 1 then
    perform public.fn_raise('E_LAST_SUPER_ADMIN');
  end if;

  -- These references are optional annotations, not business transactions. Clear them
  -- so the Auth cascade can remove the profile without touching financial history.
  update public.app_errors set resolved_by = null where resolved_by = p_profile;

  perform public.fn_audit(
    'delete_user', 'profiles', p_profile::text, to_jsonb(v_profile), null,
    p_reason, jsonb_build_object('status', 'requested')
  );
  return jsonb_build_object(
    'id', v_profile.id, 'username', v_profile.username,
    'display_name', v_profile.display_name,
    'employee_id', v_profile.employee_id,
    'is_super_admin', v_is_super
  );
end;
$function$;

revoke all on function public.rpc_prepare_user_deletion(uuid,text) from public;
grant execute on function public.rpc_prepare_user_deletion(uuid,text) to authenticated, service_role;

commit;
