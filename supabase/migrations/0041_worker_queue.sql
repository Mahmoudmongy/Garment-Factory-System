-- =============================================================================
-- 0041 — Worker self-service queue
--
-- The worker screen has always read {pay_basis, available, holding} from
-- rpc_my_work, but the applied definition returned a flat TABLE. Every read of
-- data.available was therefore undefined, so the screen rendered an empty
-- queue for every worker even when work existed. The shape the screen expects
-- lived only in supabase/legacy/migrations_v1/, which apply_migrations.py never
-- runs. This restores it against the columns that actually exist.
--
-- Readiness is not reimplemented here: v_ui_bundle_queue already derives it from
-- production_order_stages.depends_on, so a stage opens exactly when every stage
-- it depends on has been received in full for that bundle. Parallel roots
-- (collar/chest/back) open together; assembly stays shut until all three are in.
--
-- Craft filtering: an employee with craft_stages set only sees those stages. An
-- empty craft_stages means "not specialised", and they see the whole plan.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_my_work() — the caller's own queue, derived from their profile.
--
-- Returns:
--   employee_id, pay_basis,
--   available[] — ready stages the caller may take right now
--   holding[]   — assignments currently in their hands
-- -----------------------------------------------------------------------------
-- The applied definition returns a TABLE; the return type has to change to
-- jsonb, and postgres will not alter that in place.
drop function if exists public.rpc_my_work();

create or replace function public.rpc_my_work()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_emp    uuid;
  v_crafts text[];
begin
  select p.employee_id, e.craft_stages
    into v_emp, v_crafts
    from public.profiles p
    join public.employees e on e.id = p.employee_id
   where p.id = auth.uid();

  if v_emp is null then
    perform public.fn_raise('E_NO_EMPLOYEE_LINKED', 'your login is not linked to an employee card');
  end if;

  return jsonb_build_object(
    'employee_id', v_emp,
    /* This rebuild prices every job per stage (production_order_stages.rate), so
       piece work is the only basis that exists. The legacy screen also understood
       monthly/weekly, which came from employee_pay_terms — a table this schema
       never had. Reporting 'piece' is accurate; the other two would be invented. */
    'pay_basis', 'piece',

    /* Ready, unclaimed, not already finished, and in this worker's craft.
       v_ui_bundle_queue gives one row per (bundle, stage) with deps_done and
       open_assignment already worked out. */
    'available', coalesce((
      select jsonb_agg(row_to_json(q) order by q.stage_seq, q.bundle_code)
      from (
        select
          q.bundle_id,
          q.bundle_code,
          q.order_id,
          q.order_code,
          q.stage_code,
          q.stage_name,
          q.stage_seq,
          q.quantity,
          q.rate          as piece_rate,
          o.model         as model_name,
          q.size,
          q.colour_label,
          q.colour
        from public.v_ui_bundle_queue q
        join public.production_orders o on o.id = q.order_id
        where q.deps_done
          and not q.stage_done
          and not q.open_assignment
          and (
            coalesce(array_length(v_crafts, 1), 0) = 0
            or q.stage_code = any (v_crafts)
          )
      ) q
    ), '[]'::jsonb),

    /* What is in their hands: open assignments, with what they already
       submitted (if they have) so the screen can say "waiting for the foreman". */
    'holding', coalesce((
      select jsonb_agg(jsonb_build_object(
               'assignment_id', wa.id,
               'bundle_id',     wa.bundle_id,
               'bundle_code',   b.op_code,
               'order_id',      b.order_id,
               'order_code',    o.code,
               'model_name',    o.model,
               'size',          b.size,
               'colour',        b.color,
               'colour_label',  b.color,
               'quantity',      wa.quantity,
               'stage_code',    wa.stage_code,
               'stage_name',    s.name_ar,
               'piece_rate',    wa.rate,
               'assigned_at',   wa.assigned_at,
               'submitted_at',  (select max(wr.created_at) from public.work_receipts wr
                                  where wr.assignment_id = wa.id)
             ) order by wa.assigned_at desc)
      from public.work_assignments wa
      join public.bundles b on b.id = wa.bundle_id
      join public.production_orders o on o.id = b.order_id
      left join public.production_order_stages s
             on s.order_id = b.order_id and s.stage_code = wa.stage_code
      where wa.employee_id = v_emp and wa.status = 'open'
    ), '[]'::jsonb)
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_claim_work(p_bundle, p_stage) — a worker takes a ready bundle themselves.
--
-- The insert is the lock. Two workers tapping at the same instant both pass the
-- "is it open?" read, so the decision has to be made by the database: the
-- partial unique index below lets exactly one open assignment exist per
-- (bundle, stage), and the loser gets a specific, translatable error instead of
-- a duplicate row or a generic failure.
-- -----------------------------------------------------------------------------
create unique index if not exists work_assignments_one_open_idx
  on public.work_assignments (bundle_id, stage_code)
  where status = 'open';

create or replace function public.rpc_claim_work(p_bundle uuid, p_stage text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_emp    uuid;
  v_crafts text[];
  v_rate   numeric;
  v_qty    integer;
  v_row    public.work_assignments;
begin
  perform public.fn_require('production.self_assign');

  select p.employee_id, e.craft_stages
    into v_emp, v_crafts
    from public.profiles p
    join public.employees e on e.id = p.employee_id
   where p.id = auth.uid();

  if v_emp is null then
    perform public.fn_raise('E_NO_EMPLOYEE_LINKED', 'your login is not linked to an employee card');
  end if;

  if coalesce(array_length(v_crafts, 1), 0) > 0
     and not (p_stage = any (v_crafts)) then
    perform public.fn_raise('E_STAGE_NOT_YOUR_CRAFT', p_stage);
  end if;

  /* Read the bundle row first so a bad bundle code is a clear error, and so the
     rate carries the same locking as the assignment. */
  select b.quantity, s.rate
    into v_qty, v_rate
    from public.bundles b
    join public.production_order_stages s
      on s.order_id = b.order_id and s.stage_code = p_stage
   where b.id = p_bundle;

  if v_rate is null then
    perform public.fn_raise('E_INVALID', 'this stage is not part of the order plan');
  end if;

  /* Not ready yet, or already finished: both are "not in your queue", but the
     reasons are different and the worker deserves to know which. */
  if exists (
    select 1 from public.v_ui_bundle_queue q
     where q.bundle_id = p_bundle and q.stage_code = p_stage and q.stage_done
  ) then
    perform public.fn_raise('E_STAGE_DONE', p_stage);
  end if;

  if not exists (
    select 1 from public.v_ui_bundle_queue q
     where q.bundle_id = p_bundle and q.stage_code = p_stage and q.deps_done
  ) then
    perform public.fn_raise('E_STAGE_NOT_READY', p_stage);
  end if;

  begin
    insert into public.work_assignments
      (bundle_id, stage_code, employee_id, quantity, rate, created_by)
    values
      (p_bundle, p_stage, v_emp, v_qty, v_rate, auth.uid())
    returning * into v_row;
  exception when unique_violation then
    /* Somebody else's row committed between the check and the insert. */
    perform public.fn_raise('E_ALREADY_TAKEN', p_stage);
  end;

  update public.bundles set status = 'in_progress'
   where id = p_bundle and status = 'open';

  perform public.fn_audit('claim', 'work_assignments', v_row.id::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

revoke all on function public.rpc_my_work() from anon;
revoke all on function public.rpc_claim_work(uuid, text) from anon;
grant execute on function public.rpc_my_work() to authenticated;
grant execute on function public.rpc_claim_work(uuid, text) to authenticated;
