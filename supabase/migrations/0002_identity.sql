-- =============================================================================
-- 0002 — Identity: profiles, roles, permissions, audit
--
-- Reference shape (verified against the live system):
--   profiles          id (== auth.users.id), username, display_name, employee_id
--   roles             id uuid, code, name_ar, is_superuser, is_system
--   permissions       key, module, description_ar
--   role_permissions  (role_id, permission_key)
--   user_roles        (profile_id, role_id)
--   user_permissions  (profile_id, permission_key, effect: grant|deny)
--
-- Effective permission = (superuser role) OR (role grant) OR (user grant),
-- minus any user deny. Deny always wins.
-- =============================================================================

create table if not exists public.profiles (
  id            uuid primary key references auth.users (id) on delete cascade,
  employee_id   uuid,
  username      text not null unique,
  display_name  text not null,
  is_active     boolean not null default true,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table if not exists public.roles (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique,
  name_ar       text not null,
  description   text,
  is_superuser  boolean not null default false,
  is_system     boolean not null default true,
  is_active     boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table if not exists public.permissions (
  key            text primary key,
  module         text not null,
  description_ar text not null,
  is_active      boolean not null default true
);

create table if not exists public.role_permissions (
  role_id        uuid not null references public.roles (id) on delete cascade,
  permission_key text not null references public.permissions (key) on delete cascade,
  primary key (role_id, permission_key)
);

create table if not exists public.user_roles (
  profile_id uuid not null references public.profiles (id) on delete cascade,
  role_id    uuid not null references public.roles (id) on delete cascade,
  granted_by uuid,
  granted_at timestamptz not null default now(),
  primary key (profile_id, role_id)
);

create table if not exists public.user_permissions (
  profile_id     uuid not null references public.profiles (id) on delete cascade,
  permission_key text not null references public.permissions (key) on delete cascade,
  effect         text not null check (effect in ('grant', 'deny')),
  granted_by     uuid,
  granted_at     timestamptz not null default now(),
  primary key (profile_id, permission_key)
);

-- -----------------------------------------------------------------------------
-- has_permission: the single gate every RPC and every RLS policy calls.
-- Written as SECURITY DEFINER so reading the grant tables never recurses
-- through the policies that protect them.
-- -----------------------------------------------------------------------------
create or replace function public.has_permission(p_key text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.is_active
      and (
        -- explicit deny beats everything
        not exists (
          select 1 from public.user_permissions up
          where up.profile_id = p.id
            and up.permission_key = p_key
            and up.effect = 'deny'
        )
      )
      and (
        exists (
          select 1
          from public.user_roles ur
          join public.roles r on r.id = ur.role_id
          where ur.profile_id = p.id
            and r.is_active
            and r.is_superuser
        )
        or exists (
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
$$;

create or replace function public.fn_require(p_key text)
returns void
language plpgsql
stable
as $$
begin
  if not public.has_permission(p_key) then
    perform public.fn_raise('E_FORBIDDEN', 'missing permission ' || p_key);
  end if;
end;
$$;

-- The effective permission list for the signed-in user, as a flat array.
-- The client caches this in localStorage and gates the UI on it.
create or replace function public.rpc_my_permissions()
returns text[]
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(array_agg(distinct k.key order by k.key), '{}')
  from public.permissions k
  where k.is_active
    and public.has_permission(k.key);
$$;

-- -----------------------------------------------------------------------------
-- Audit trail. A view over an append-only table keeps the shape the reference
-- exposes (v_audit_log) while letting triggers write without RLS friction.
-- -----------------------------------------------------------------------------
create table if not exists public.audit_events (
  id          bigserial primary key,
  occurred_at timestamptz not null default now(),
  user_id     uuid,
  employee_id uuid,
  action      text not null,
  entity_type text not null,
  entity_id   text,
  old_values  jsonb,
  new_values  jsonb,
  reason      text,
  metadata    jsonb not null default '{}'::jsonb
);

create index if not exists audit_events_occurred_idx
  on public.audit_events (occurred_at desc);
create index if not exists audit_events_entity_idx
  on public.audit_events (entity_type, entity_id);

create or replace function public.fn_audit(
  p_action      text,
  p_entity_type text,
  p_entity_id   text,
  p_old         jsonb default null,
  p_new         jsonb default null,
  p_reason      text default null,
  p_metadata    jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_employee uuid;
begin
  select employee_id into v_employee from public.profiles where id = auth.uid();

  insert into public.audit_events
    (user_id, employee_id, action, entity_type, entity_id, old_values, new_values, reason, metadata)
  values
    (auth.uid(), v_employee, p_action, p_entity_type, p_entity_id, p_old, p_new, p_reason,
     coalesce(p_metadata, '{}'::jsonb));
end;
$$;

create or replace view public.v_audit_log as
  select id, occurred_at, user_id, employee_id, action, entity_type, entity_id,
         old_values, new_values, reason, metadata
  from public.audit_events;
