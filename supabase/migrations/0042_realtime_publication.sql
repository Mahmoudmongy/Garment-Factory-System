-- =============================================================================
-- 0042 — Realtime for the production floor
--
-- Only the tables the floor needs to see change live in the moment it happens:
-- a worker taking a bundle, the foreman receiving it, and a stage plan edit that
-- changes what is ready next. Everything else stays off the publication so the
-- WAL does not ship rows nobody is watching.
--
-- Delivery is already permission-scoped, and this migration is what makes that
-- true rather than aspirational: Supabase Realtime evaluates each subscriber's
-- RLS policies before it sends a row. The policies from 0015 gate every one of
-- these tables on a permission (production.order.view here), so a worker's
-- socket cannot receive an expense or an invoice row even though the same
-- connection carries the whole session. Nothing is filtered in JavaScript,
-- because a client-side filter would only be a suggestion.
--
-- REPLICA IDENTITY FULL: without it, a DELETE or an UPDATE event carries only
-- the primary key, so RLS cannot be checked against the old row and Realtime
-- falls back to refusing the event. With it the old row travels, the policy is
-- evaluated, and the event is delivered only to sockets allowed to see it.
-- =============================================================================

do $$
declare
  v_table text;
begin
  -- The publication is created by Supabase itself; do not create a second one.
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;

  foreach v_table in array array[
    'work_assignments',        -- taken / received: the core hand-over signal
    'work_receipts',           -- what came back, drives wage totals
    'bundles',                 -- status flips open -> in_progress -> done
    'production_order_stages'  -- a plan edit changes what is ready next
  ] loop
    if not exists (
      select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = v_table
    ) then
      execute format('alter publication supabase_realtime add table public.%I', v_table);
    end if;

    execute format('alter table public.%I replica identity full', v_table);
  end loop;
end $$;

-- The queue view is what the worker screen actually lists, and a view cannot be
-- published. A stage becoming ready is a consequence of a receipt landing, so
-- work_receipts above is the trigger the screen listens to.
