-- =============================================================================
-- 0020 — Bundle queue read model
--
-- The production screens do not read bundles. They read the *state of a bundle
-- at one stage*: is this stage open for this bundle, are the stages it depends on
-- done, who is holding it right now. That is a different grain — one row per
-- (bundle, stage) — so it cannot be a wider v_ui_bundles.
--
-- v_ui_bundles also lost `size` and `barcode`: v2 bundles carry a colour but no
-- size column, and the operational code lives on `op_code`. The queue exposes
-- those under the names the screens already use, so nothing has to change there.
-- =============================================================================

drop view if exists public.v_ui_bundle_queue cascade;

create or replace view public.v_ui_bundle_queue as
  select
    b.id                                    as bundle_id,
    b.op_code                               as bundle_code,
    b.op_code                               as code,
    b.op_code                               as barcode,
    b.order_id,
    o.code                                  as order_code,
    b.quantity,
    null::text                              as size,
    b.color                                 as colour,
    b.color                                 as colour_label,
    b.status                                as bundle_status,
    s.stage_code,
    s.name_ar                               as stage_name,
    s.seq                                   as stage_seq,
    s.rate,

    /* A stage is ready when every stage it depends on has been fully received
       for this bundle. depends_on is an array of stage codes on the template. */
    coalesce((
      select bool_and(coalesce(done.accepted, 0) >= b.quantity)
      from unnest(coalesce(s.depends_on, '{}'::text[])) as dep(code)
      left join lateral (
        select sum(wr.accepted) as accepted
        from work_assignments wa
        join work_receipts wr on wr.assignment_id = wa.id
        where wa.bundle_id = b.id and wa.stage_code = dep.code
      ) done on true
    ), true)                                as deps_done,

    /* Received in full at this stage, counting only accepted pieces. */
    coalesce((
      select sum(wr.accepted) >= b.quantity
      from work_assignments wa
      join work_receipts wr on wr.assignment_id = wa.id
      where wa.bundle_id = b.id and wa.stage_code = s.stage_code
    ), false)                               as stage_done,

    /* Handed to a worker and not yet received back. */
    (
      select wa.id
      from work_assignments wa
      where wa.bundle_id = b.id and wa.stage_code = s.stage_code and wa.status = 'open'
      order by wa.assigned_at desc
      limit 1
    )                                       as open_assignment_id,

    (
      select e.full_name
      from work_assignments wa
      join employees e on e.id = wa.employee_id
      where wa.bundle_id = b.id and wa.stage_code = s.stage_code and wa.status = 'open'
      order by wa.assigned_at desc
      limit 1
    )                                       as current_holder,

    exists (
      select 1 from work_assignments wa
      where wa.bundle_id = b.id and wa.stage_code = s.stage_code and wa.status = 'open'
    )                                       as open_assignment,

    coalesce((
      select sum(wr.accepted)
      from work_assignments wa
      join work_receipts wr on wr.assignment_id = wa.id
      where wa.bundle_id = b.id and wa.stage_code = s.stage_code
    ), 0)::integer                          as accepted_qty,

    coalesce((
      select sum(wr.rejected)
      from work_assignments wa
      join work_receipts wr on wr.assignment_id = wa.id
      where wa.bundle_id = b.id and wa.stage_code = s.stage_code
    ), 0)::integer                          as rejected_qty

  from public.bundles b
  join public.production_orders o on o.id = b.order_id
  join public.production_order_stages s on s.order_id = b.order_id
  where b.status <> 'cancelled';

comment on view public.v_ui_bundle_queue is
  'One row per (bundle, stage) with readiness, progress and current holder.';

-- Same posture as 0019: run as the caller so table-level rules still apply,
-- and readable by signed-in users only.
alter view public.v_ui_bundle_queue set (security_invoker = true);
revoke all on public.v_ui_bundle_queue from anon;
grant select on public.v_ui_bundle_queue to authenticated;
