-- =============================================================================
-- 0016 — RPC: user and role administration
--
-- Roles are data, not code: an admin can hand a role permissions and assign it.
-- Only `admin` is special (is_superuser), and it is protected: it cannot be
-- removed from the last admin, nor from yourself.
--
-- Roles are passed by `code`, not id, because that is what the reference does.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_assign_role(p_profile, p_role_code, p_reason)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_assign_role(
  p_profile   uuid,
  p_role_code text,
  p_reason    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_role public.roles;
begin
  perform public.fn_require('system.user.manage');

  select * into v_role from public.roles where code = p_role_code and is_active;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'role ' || p_role_code || ' not found');
  end if;

  if not exists (select 1 from public.profiles where id = p_profile) then
    perform public.fn_raise('E_NOT_FOUND', 'profile not found');
  end if;

  insert into public.user_roles (profile_id, role_id, granted_by)
  values (p_profile, v_role.id, auth.uid())
  on conflict (profile_id, role_id) do nothing;

  perform public.fn_audit('assign_role', 'user_roles', p_profile::text, null,
                          jsonb_build_object('role', p_role_code), p_reason);
  return jsonb_build_object('profile_id', p_profile, 'role', p_role_code);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_revoke_role(p_profile, p_role_code, p_reason)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_revoke_role(
  p_profile   uuid,
  p_role_code text,
  p_reason    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_role public.roles;
begin
  perform public.fn_require('system.user.manage');

  select * into v_role from public.roles where code = p_role_code;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'role ' || p_role_code || ' not found');
  end if;

  -- never let the last admin lock everyone out
  if v_role.is_superuser then
    if p_profile = auth.uid() then
      perform public.fn_raise('E_INVALID', 'you cannot remove your own admin role');
    end if;
    if (select count(*) from public.user_roles ur
          join public.roles r on r.id = ur.role_id
         where r.is_superuser) <= 1 then
      perform public.fn_raise('E_INVALID', 'there must always be one admin');
    end if;
  end if;

  delete from public.user_roles
   where profile_id = p_profile and role_id = v_role.id;

  perform public.fn_audit('revoke_role', 'user_roles', p_profile::text, null,
                          jsonb_build_object('role', p_role_code), p_reason);
  return jsonb_build_object('profile_id', p_profile, 'role', p_role_code);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_set_user_permission(p_profile, p_key, p_effect, p_reason)
-- p_effect: 'grant' | 'deny' | null. Null clears the override so the role's
-- grant applies again.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_set_user_permission(
  p_profile uuid,
  p_key     text,
  p_effect  text,
  p_reason  text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  perform public.fn_require('system.user.manage');

  if not exists (select 1 from public.profiles where id = p_profile) then
    perform public.fn_raise('E_NOT_FOUND', 'profile not found');
  end if;
  if not exists (select 1 from public.permissions where key = p_key) then
    perform public.fn_raise('E_NOT_FOUND', 'permission ' || p_key || ' not found');
  end if;
  if p_effect is not null and p_effect not in ('grant', 'deny') then
    perform public.fn_raise('E_INVALID', 'effect must be grant, deny or null');
  end if;

  if p_effect is null then
    delete from public.user_permissions
     where profile_id = p_profile and permission_key = p_key;
  else
    insert into public.user_permissions (profile_id, permission_key, effect, granted_by)
    values (p_profile, p_key, p_effect, auth.uid())
    on conflict (profile_id, permission_key)
      do update set effect = excluded.effect, granted_by = excluded.granted_by,
                    granted_at = now();
  end if;

  perform public.fn_audit('set_permission', 'user_permissions', p_profile::text, null,
                          jsonb_build_object('permission', p_key, 'effect', p_effect), p_reason);
  return jsonb_build_object('profile_id', p_profile, 'permission', p_key, 'effect', p_effect);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_set_profile_active(p_profile, p_active, p_reason)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_set_profile_active(
  p_profile uuid,
  p_active  boolean,
  p_reason  text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.profiles;
begin
  perform public.fn_require('system.user.manage');

  if p_profile = auth.uid() and not coalesce(p_active, true) then
    perform public.fn_raise('E_INVALID', 'you cannot disable your own account');
  end if;

  update public.profiles set is_active = coalesce(p_active, true), updated_at = now()
   where id = p_profile
  returning * into v_row;

  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'profile not found');
  end if;

  perform public.fn_audit(case when p_active then 'activate' else 'deactivate' end,
                          'profiles', p_profile::text, null, to_jsonb(v_row), p_reason);
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_profile(p_patch) — self-service: display name only.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_profile(p_patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.profiles;
begin
  if auth.uid() is null then
    perform public.fn_raise('E_FORBIDDEN', 'not signed in');
  end if;

  update public.profiles
     set display_name = coalesce(nullif(btrim(coalesce(p_patch ->> 'display_name', '')), ''),
                                 display_name),
         updated_at = now()
   where id = auth.uid()
  returning * into v_row;

  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'profile not found');
  end if;

  perform public.fn_audit('update', 'profiles', v_row.id::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_assign_role_permission(p_role, p_key, p_effect) — edit what a role grants.
-- The superuser role is not editable: it already has everything.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_assign_role_permission(
  p_role   text,
  p_key    text,
  p_effect text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_role public.roles;
begin
  perform public.fn_require('system.user.manage');

  select * into v_role from public.roles where code = p_role;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'role not found');
  end if;
  if v_role.is_superuser then
    perform public.fn_raise('E_INVALID', 'the admin role always has every permission');
  end if;
  if not exists (select 1 from public.permissions where key = p_key) then
    perform public.fn_raise('E_NOT_FOUND', 'permission not found');
  end if;
  if p_effect not in ('grant', 'deny') then
    perform public.fn_raise('E_INVALID', 'effect must be grant or deny');
  end if;

  if p_effect = 'grant' then
    insert into public.role_permissions (role_id, permission_key)
    values (v_role.id, p_key) on conflict do nothing;
  else
    delete from public.role_permissions
     where role_id = v_role.id and permission_key = p_key;
  end if;

  perform public.fn_audit('set_role_permission', 'role_permissions', v_role.id::text, null,
                          jsonb_build_object('permission', p_key, 'effect', p_effect));
  return jsonb_build_object('role', p_role, 'permission', p_key, 'effect', p_effect);
end;
$$;
