-- Editing and stopping a machine.
--
-- The screens called rpc_update_machine, but no migration ever defined it, so
-- "تعديل" and "إيقاف الماكينة" both failed with "function does not exist".
-- This adds the two paths the machine screen needs:
--
--   rpc_update_machine  - rename, re-kind, re-locate, free-text notes.
--   rpc_stop_machine    - stop with a reason. The reason is mandatory and lands
--                         in the audit trail, because a stopped machine is how
--                         the floor learns why work is not moving.
--
-- Restarting a machine is the same call with p_active = true, and needs no
-- reason: going back to work should never be blocked by paperwork.

-- -----------------------------------------------------------------------------
-- rpc_update_machine(p_id, p_patch)
--   p_patch: { name?, kind?, location?, notes? }
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_machine(
  p_id    uuid,
  p_patch jsonb,
  p_key   text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.machines;
  v_new public.machines;
begin
  perform public.fn_require('machine.create');

  select * into v_old from public.machines where id = p_id for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'machine not found');
  end if;

  update public.machines set
    name     = coalesce(nullif(btrim(coalesce(p_patch ->> 'name', '')), ''), name),
    kind     = case when p_patch ? 'kind'
                    then nullif(btrim(coalesce(p_patch ->> 'kind', '')), '')
                    else kind end,
    location = case when p_patch ? 'location'
                    then nullif(btrim(coalesce(p_patch ->> 'location', '')), '')
                    else location end,
    notes    = case when p_patch ? 'notes'
                    then nullif(btrim(coalesce(p_patch ->> 'notes', '')), '')
                    else notes end
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'machines', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_stop_machine(p_id, p_active, p_reason)
--
-- p_active = false stops the machine and demands a reason.
-- p_active = true  restarts it; the reason is optional.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_stop_machine(
  p_id     uuid,
  p_active boolean,
  p_reason text default null,
  p_key    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old    public.machines;
  v_new    public.machines;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  perform public.fn_require('machine.create');

  select * into v_old from public.machines where id = p_id for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'machine not found');
  end if;

  if p_active is null then
    perform public.fn_raise('E_REQUIRED', 'say whether the machine stops or restarts');
  end if;
  if not p_active and v_reason is null then
    perform public.fn_raise('E_REQUIRED', 'write why the machine is stopping');
  end if;

  update public.machines set is_active = p_active where id = p_id
  returning * into v_new;

  perform public.fn_audit(
    case when p_active then 'restart' else 'stop' end,
    'machines', p_id::text, to_jsonb(v_old), to_jsonb(v_new),
    v_reason
  );
  return to_jsonb(v_new);
end;
$$;

-- The blanket grant in 0015 only covered what existed then.
grant execute on function public.rpc_update_machine(uuid, jsonb, text) to authenticated;
grant execute on function public.rpc_stop_machine(uuid, boolean, text, text) to authenticated;
