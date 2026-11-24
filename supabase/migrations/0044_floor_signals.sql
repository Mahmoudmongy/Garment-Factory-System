-- =============================================================================
-- 0044 — floor signals: a money-free event stream the whole floor may watch
--
-- 0042 published work_assignments and work_receipts. That was wrong for the
-- worker, and the reason is worth writing down: those tables are gated on
-- production.order.view, which a worker does not hold. Realtime only delivers a
-- row when RLS lets the subscriber read it, so a worker's socket would have
-- received nothing at all. Granting them production.order.view would "fix" that
-- by letting every worker read every assignment and receipt in the factory —
-- including other people's piece rates and wages. Refusing to leak pay data to
-- the floor is not negotiable, so the fix is a table with nothing to leak.
--
-- floor_signals carries only what the floor needs to know in order to re-read
-- its own permitted view: something changed for this bundle at this stage. No
-- amounts, no rates, no prices. Everyone with a claim on floor work may read it,
-- which makes the delivered payload identical for worker and foreman.
--
-- The client never renders these rows. A signal means "call rpc_my_work again";
-- rpc_my_work is SECURITY DEFINER and already decides what each caller may see.
-- The signal cannot widen anyone's access because it contains no business data.
-- =============================================================================

create table if not exists public.floor_signals (
  id          bigserial primary key,
  bundle_id   uuid,
  bundle_code text,
  stage_code  text,
  kind        text not null,   -- taken | received | bundle_status | plan_changed
  at          timestamptz not null default now()
);

create index if not exists floor_signals_at_idx on public.floor_signals (at desc);

-- A signal is a notification, not a ledger. The table is pruned so it cannot
-- grow into a shadow copy of production history.
create or replace function public.fn_trim_floor_signals()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  delete from public.floor_signals where at < now() - interval '2 days';
  return null;
end;
$$;

drop trigger if exists floor_signals_trim on public.floor_signals;
create trigger floor_signals_trim
  after insert on public.floor_signals
  for each statement execute function public.fn_trim_floor_signals();

-- ---------------------------------------------------------------- emitters
create or replace function public.fn_emit_assignment_signal()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_code text;
begin
  select op_code into v_code from public.bundles where id = new.bundle_id;
  insert into public.floor_signals (bundle_id, bundle_code, stage_code, kind)
  values (new.bundle_id, v_code, new.stage_code,
          case when tg_op = 'INSERT' then 'taken' else 'received' end);
  return null;
end;
$$;

drop trigger if exists work_assignments_signal_ins on public.work_assignments;
create trigger work_assignments_signal_ins
  after insert on public.work_assignments
  for each row execute function public.fn_emit_assignment_signal();

drop trigger if exists work_assignments_signal_upd on public.work_assignments;
create trigger work_assignments_signal_upd
  after update of status on public.work_assignments
  for each row
  when (old.status is distinct from new.status)
  execute function public.fn_emit_assignment_signal();

/* A plan edit changes which stages are ready, so the queue has to be re-read
   even though nobody touched a bundle. */
create or replace function public.fn_emit_plan_signal()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.floor_signals (bundle_id, bundle_code, stage_code, kind)
  values (null, null, null, 'plan_changed');
  return null;
end;
$$;

drop trigger if exists production_order_stages_signal on public.production_order_stages;
create trigger production_order_stages_signal
  after insert or update or delete on public.production_order_stages
  for each statement execute function public.fn_emit_plan_signal();

-- ------------------------------------------------------------------- access
alter table public.floor_signals enable row level security;

/* Readable by anyone whose job is on the floor: workers (self_assign) and
   anyone who may already see orders. Deliberately no write policy — the only
   writers are the SECURITY DEFINER triggers above. */
drop policy if exists floor_signals_select on public.floor_signals;
create policy floor_signals_select on public.floor_signals
  for select to authenticated
  using (public.has_permission('production.self_assign')
      or public.has_permission('production.order.view'));

revoke all on public.floor_signals from public, anon;
grant select on public.floor_signals to authenticated;

-- Signalling tables are what the client subscribes to now. The money-bearing
-- tables from 0042 stay published for managers who may already read them, but
-- they are no longer the floor's path to freshness.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime' and schemaname = 'public'
       and tablename = 'floor_signals'
  ) then
    alter publication supabase_realtime add table public.floor_signals;
  end if;
end $$;

alter table public.floor_signals replica identity full;
