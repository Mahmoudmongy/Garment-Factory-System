-- 0040 — the profile RPC the admin-create-user Edge Function calls.
--
-- The Edge Function has always called rpc_create_profile. The function only ever
-- existed in supabase/legacy/migrations_v1/, which tools/apply_migrations.py does
-- not apply, so creating a login account failed every time:
--
--   auth user created  →  rpc_create_profile does not exist  →  400
--   →  the function deletes the auth user to avoid an orphan
--   →  the screen shows a generic failure and nothing is saved
--
-- The legacy body could not have worked here anyway: it calls
-- fn_require_permission (this schema calls it fn_require) and writes
-- user_roles.role_key (this schema stores role_id). It was rewritten against
-- the current schema rather than copied.
--
-- The caller's JWT is what arrives here, so fn_require and fn_audit run as the
-- calling profile — the permission check and the audit row stay in the database.

create or replace function public.rpc_create_profile(
  p_user uuid,
  p_username text,
  p_display text default null,
  p_employee uuid default null,
  p_roles text[] default '{}'
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_id   uuid;
  v_name text := lower(btrim(coalesce(p_username, '')));
  v_row  public.profiles;
begin
  perform public.fn_require('system.user.manage');

  if v_name = '' then
    perform public.fn_raise('E_USERNAME_REQUIRED');
  end if;
  if v_name !~ '^[a-z0-9._-]{3,30}$' then
    perform public.fn_raise('E_USERNAME_INVALID', v_name);
  end if;
  if exists (select 1 from public.profiles where username = v_name) then
    perform public.fn_raise('E_USERNAME_TAKEN', v_name);
  end if;
  -- One login per employee: a second account on the same employee would make
  -- "whose account is this" ambiguous in the audit trail.
  if p_employee is not null
     and exists (select 1 from public.profiles where employee_id = p_employee) then
    perform public.fn_raise('E_EMPLOYEE_HAS_LOGIN');
  end if;

  insert into public.profiles (id, username, display_name, employee_id, created_by)
  values (
    p_user,
    v_name,
    coalesce(nullif(btrim(coalesce(p_display, '')), ''), v_name),
    p_employee,
    auth.uid()
  )
  returning * into v_row;

  -- Roles arrive as codes because that is what the UI selects; unknown codes are
  -- ignored rather than raising, so a stale browser tab cannot fail the whole
  -- account creation after the auth user already exists.
  insert into public.user_roles (profile_id, role_id, granted_by)
  select v_row.id, r.id, auth.uid()
    from unnest(coalesce(p_roles, '{}')) as wanted(code)
    join public.roles r on r.code = wanted.code and r.is_active
  on conflict do nothing;

  perform public.fn_audit('insert', 'profiles', v_row.id::text, null, to_jsonb(v_row));

  return jsonb_build_object('id', v_row.id, 'username', v_row.username,
                            'display_name', v_row.display_name);
end $$;

revoke all on function public.rpc_create_profile(uuid, text, text, uuid, text[]) from public;
grant execute on function public.rpc_create_profile(uuid, text, text, uuid, text[]) to authenticated;
