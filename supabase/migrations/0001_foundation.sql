-- =============================================================================
-- 0001 — Foundation: extensions, schemas, shared helpers
--
-- This schema is a from-scratch rebuild matching the reference system exactly:
-- same table names, same column names, same RPC names and argument names.
-- It is intentionally independent of the previous migration set, which is
-- archived under supabase/legacy/migrations_v1 for reference.
-- =============================================================================

create extension if not exists "pgcrypto";
create extension if not exists "pg_trgm";

-- -----------------------------------------------------------------------------
-- Raised errors carry a stable code so the client can translate them.
-- The client reads `error.details` first, then maps `error.message`.
-- -----------------------------------------------------------------------------
create or replace function public.fn_raise(p_code text, p_message text)
returns void
language plpgsql
immutable
as $$
begin
  raise exception '%', p_message using errcode = 'P0001', detail = p_code;
end;
$$;

-- Idempotency: a retried request must not double-post.
-- Callers pass a stable p_key per user action. The key is scoped per function
-- and stored with a hash of the request body, so replaying a key with different
-- data is refused instead of silently returning the wrong answer.
--
-- A dedicated table beats per-table columns: every RPC can use it, including
-- ones that write several tables at once.
create table if not exists public.rpc_idempotency (
  fn           text not null,
  key          text not null,
  request_hash text not null,
  result       jsonb,
  created_by   uuid,
  created_at   timestamptz not null default now(),
  primary key (fn, key)
);

create index if not exists rpc_idempotency_created_idx
  on public.rpc_idempotency (created_at desc);

create or replace function public.fn_request_hash(p_payload jsonb)
returns text
language sql
immutable
-- pgcrypto lives in `extensions` on Supabase and in `public` on a plain
-- Postgres. Both are on the path so `digest()` resolves either way.
set search_path = public, extensions, pg_temp
as $$
  select encode(digest(coalesce(p_payload, '{}'::jsonb)::text, 'sha256'), 'hex');
$$;

-- Returns the stored result when this key was already used with the same body.
-- Raises when the body differs. Null means "first time, go ahead".
create or replace function public.fn_replay(p_fn text, p_key text, p_hash text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.rpc_idempotency;
begin
  if p_key is null or p_key = '' then
    return null;
  end if;

  select * into v_row
    from public.rpc_idempotency
   where fn = p_fn and key = p_key;

  if not found then
    return null;
  end if;

  if v_row.request_hash <> p_hash then
    perform public.fn_raise('E_IDEMPOTENCY_CONFLICT',
      'the same key was already used with different data');
  end if;

  return v_row.result;
end;
$$;

-- Records a completed call so a retry can be answered without repeating it.
create or replace function public.fn_remember(p_fn text, p_key text, p_hash text, p_result jsonb)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if p_key is null or p_key = '' then
    return;
  end if;

  insert into public.rpc_idempotency (fn, key, request_hash, result, created_by)
  values (p_fn, p_key, p_hash, p_result, auth.uid())
  on conflict (fn, key) do nothing;
end;
$$;

-- Generic money rounding: the reference keeps numeric and rounds to 2dp at the
-- edges. Rounding lives in one place so reports and forms agree.
create or replace function public.fn_money(p_value numeric)
returns numeric
language sql
immutable
as $$
  select round(coalesce(p_value, 0), 2);
$$;

-- Codes are sequential per prefix: CUS0001, EMP0007, PO0013, ITM0015, MCH0005.
-- A counter table beats max(code)+1 because it survives deletions.
create table if not exists public.code_counters (
  prefix      text primary key,
  last_value  integer not null default 0
);

create or replace function public.fn_next_code(p_prefix text, p_width integer default 4)
returns text
language plpgsql
as $$
declare
  v_next integer;
begin
  insert into public.code_counters (prefix, last_value)
  values (p_prefix, 1)
  on conflict (prefix) do update set last_value = public.code_counters.last_value + 1
  returning last_value into v_next;

  return p_prefix || lpad(v_next::text, p_width, '0');
end;
$$;

-- Every business table stamps who and when. Keeping this in one trigger keeps
-- the column set identical across tables.
-- Only touches the columns the row actually has: some tables track who edited
-- them and some do not, and a shared trigger must not assume either.
create or replace function public.fn_touch()
returns trigger
language plpgsql
as $$
begin
  new := jsonb_populate_record(new, jsonb_build_object('updated_at', now()));

  if new is not null
     and (to_jsonb(new) ? 'updated_by')
     and (to_jsonb(new) ->> 'updated_by') is null then
    new := jsonb_populate_record(new, jsonb_build_object('updated_by', auth.uid()));
  end if;

  return new;
end;
$$;
