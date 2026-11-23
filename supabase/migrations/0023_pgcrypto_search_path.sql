-- =============================================================================
-- 0023 — Resolve pgcrypto through search_path
--
-- fn_request_hash called digest() without a search_path, so it inherited the
-- caller's. On Supabase pgcrypto is installed in the `extensions` schema, which
-- is not on that path, so every idempotent write failed with
--   function digest(text, unknown) does not exist
-- That blocked every RPC that passes an idempotency key: creating a customer,
-- an invoice, an expense — the whole write layer.
--
-- Pinning the path fixes it whichever schema holds the extension.
-- =============================================================================

create or replace function public.fn_request_hash(p_payload jsonb)
returns text
language sql
immutable
set search_path = public, extensions, pg_temp
as $$
  select encode(digest(coalesce(p_payload, '{}'::jsonb)::text, 'sha256'), 'hex');
$$;
