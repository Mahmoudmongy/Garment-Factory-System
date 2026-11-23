-- =============================================================================
-- 0026 — Bring the read models back in line with the screens
--
-- The rebuilt schema renamed the columns the UI reads. app.js still asks for
-- the legacy names (accepted_qty, in_flight_qty, cut_quantity, deps_done,
-- ready_quantity …), so the order screen showed "مفيش مراحل" and the hand-over
-- and receive buttons never appeared, even though the stages were in the
-- database. Nothing type-checks a column name, so it failed at runtime only.
--
-- The approach matches 0018: expose the canonical name and the legacy alias
-- side by side, both reading the same expression, so no screen has to change.
--
-- It also restores `bundles.size`. The old program cut by size and colour; the
-- rebuilt table dropped size, the cutting form still collects it, and
-- rpc_execute_cutting threw it away. Bundles created before this migration get
-- '' — there is nothing to recover, and a NOT NULL default would invent a size.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. bundles.size, and carry it through the cutting RPC.
-- -----------------------------------------------------------------------------
alter table public.bundles add column if not exists size text;

comment on column public.bundles.size is
  'المقاس اللي اتقص عليه (M, L, 38 …). فاضي للشنط اللي اتقصت قبل 0026.';

create or replace function public.rpc_execute_cutting(
  p_order   uuid,
  p_bundles jsonb,
  p_date    date default null,
  p_key     text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order  public.production_orders;
  v_b      jsonb;
  v_seq    integer := 0;
  v_code   text;
  v_ids    uuid[] := '{}';
  v_total  integer := 0;
  v_new_id uuid;
begin
  perform public.fn_require('production.cutting.execute');

  select * into v_order from public.production_orders where id = p_order;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_order.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'only open orders can be cut');
  end if;
  if jsonb_array_length(coalesce(p_bundles, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one bundle');
  end if;

  for v_b in select * from jsonb_array_elements(p_bundles)
  loop
    if coalesce((v_b ->> 'quantity')::integer, 0) <= 0 then
      perform public.fn_raise('E_INVALID', 'bundle quantity must be greater than zero');
    end if;
    v_seq := v_seq + 1;
    v_code := coalesce(nullif(btrim(coalesce(v_b ->> 'code', '')), ''),
                       v_order.code || '-' || v_seq);

    insert into public.bundles (order_id, op_code, quantity, color, size, created_by)
    values (p_order, v_code, (v_b ->> 'quantity')::integer,
            nullif(btrim(coalesce(v_b ->> 'color', '')), ''),
            nullif(btrim(coalesce(v_b ->> 'size', '')), ''),
            auth.uid())
    returning id into v_new_id;

    v_ids := array_append(v_ids, v_new_id);

    v_total := v_total + (v_b ->> 'quantity')::integer;
  end loop;

  perform public.fn_audit('cut', 'production_orders', p_order::text, null,
                          jsonb_build_object('bundles', v_seq, 'pieces', v_total));
  return jsonb_build_object('bundles', v_seq, 'pieces', v_total, 'bundle_ids', to_jsonb(v_ids));
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. v_ui_orders: ready_quantity was dropped. The old program counted the
--    pieces that cleared the final stage and were not shipped yet.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_orders cascade;
create or replace view public.v_ui_orders as
  select
    o.id,
    o.code,
    o.customer_id,
    c.name                                as customer_name,
    c.name                                as customer,
    o.model,
    o.model                               as model_name,
    o.unit_price,
    o.unit_price                          as piece_price,
    o.quantity,
    o.order_date,
    o.due_date,
    o.closed_at,
    o.status,
    o.notes,
    o.template_id,
    coalesce(dq.delivered, 0)             as delivered_quantity,
    coalesce(dq.delivered, 0)             as delivered,
    coalesce(fq.finished, 0)              as finished_quantity,
    coalesce(cq.cut, 0)                   as cut_quantity,
    coalesce(bq.bundles, 0)               as bundle_count,
    /* الجاهز للتسليم = اللي خلّص آخر مرحلة ولسه ما اتسلمش. */
    coalesce(rq.ready, 0)                 as ready_quantity,
    case when o.quantity > 0
         then round(coalesce(cq.cut, 0)::numeric / o.quantity * 100)::integer
         else 0 end                       as cut_percent
  from public.production_orders o
  join public.customers c on c.id = o.customer_id
  left join lateral (
    select sum(d.quantity)::integer as delivered
    from public.deliveries d where d.order_id = o.id
  ) dq on true
  left join lateral (
    select sum(b.quantity)::integer as cut
    from public.bundles b where b.order_id = o.id
  ) cq on true
  left join lateral (
    select count(*)::integer as bundles
    from public.bundles b where b.order_id = o.id
  ) bq on true
  left join lateral (
    /* المرحلة النهائية هي آخر seq في خطة الأمر — الجدول مالوش is_final. */
    select sum(wr.accepted)::integer as finished
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles b on b.id = wa.bundle_id
    join public.production_order_stages s
      on s.order_id = b.order_id and s.stage_code = wa.stage_code
    where b.order_id = o.id
      and s.seq = (select max(s2.seq) from public.production_order_stages s2
                    where s2.order_id = o.id)
  ) fq on true
  left join lateral (
    select coalesce(fq2.finished, 0) - coalesce(dq2.delivered, 0) as ready
    from (select coalesce(sum(wr.accepted), 0)::integer as finished
            from public.work_receipts wr
            join public.work_assignments wa on wa.id = wr.assignment_id
            join public.bundles b on b.id = wa.bundle_id
            join public.production_order_stages s
              on s.order_id = b.order_id and s.stage_code = wa.stage_code
           where b.order_id = o.id
             and s.seq = (select max(s3.seq) from public.production_order_stages s3
                           where s3.order_id = o.id)) fq2,
         (select coalesce(sum(d.quantity), 0)::integer as delivered
            from public.deliveries d where d.order_id = o.id) dq2
  ) rq on true;

-- -----------------------------------------------------------------------------
-- 3. v_ui_order_stages: the production table reads accepted_qty / rejected_qty /
--    in_flight_qty / cut_quantity / status / deps_done. Only the canonical names
--    existed, so every stage row was filtered out and the screen said
--    "مفيش مراحل" while the stages sat in the table.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_order_stages cascade;
create or replace view public.v_ui_order_stages as
  select
    s.order_id,
    s.stage_code,
    s.stage_code                          as code,
    s.seq,
    s.name_ar,
    s.name_ar                             as stage_name,
    s.rate,
    s.rate                                as piece_price,
    s.depends_on,
    s.due_date,
    coalesce(r.accepted, 0)               as accepted,
    coalesce(r.accepted, 0)               as accepted_qty,
    coalesce(r.rejected, 0)               as rejected,
    coalesce(r.rejected, 0)               as rejected_qty,
    coalesce(r.rework, 0)                 as rework,
    coalesce(w.in_progress, 0)            as in_progress,
    coalesce(w.in_progress, 0)            as in_flight_qty,
    /* المقصوص على مستوى الأمر — كل مرحلة بتقارن نفسها بنفس الرقم. */
    coalesce(cq.cut, 0)                   as cut_quantity,
    case
      when coalesce(r.accepted, 0) = 0 and coalesce(w.in_progress, 0) = 0 then 'pending'
      when coalesce(w.in_progress, 0) > 0 then 'in_progress'
      else 'done'
    end                                   as status,
    /* المرحلة بتفتح لما اللي قبلها يخلص. الشاشة بتستخدمها عشان تعرض
       زرار "سلّم" أو تخفيه. */
    not exists (
      select 1 from unnest(s.depends_on) d
       where not exists (
         select 1 from public.work_receipts wr
         join public.work_assignments wa on wa.id = wr.assignment_id
         join public.bundles b on b.id = wa.bundle_id
         where b.order_id = s.order_id and wa.stage_code = d and wr.accepted > 0)
    )                                     as deps_done
  from public.production_order_stages s
  left join lateral (
    select sum(wr.accepted)::integer as accepted,
           sum(wr.rejected)::integer as rejected,
           sum(wr.rework)::integer   as rework
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles bu on bu.id = wa.bundle_id
    where bu.order_id = s.order_id and wa.stage_code = s.stage_code
  ) r on true
  left join lateral (
    select sum(wa.quantity)::integer as in_progress
    from public.work_assignments wa
    join public.bundles bu on bu.id = wa.bundle_id
    where bu.order_id = s.order_id and wa.stage_code = s.stage_code
      and wa.status = 'open'
  ) w on true
  left join lateral (
    select sum(b.quantity)::integer as cut
    from public.bundles b where b.order_id = s.order_id
  ) cq on true;

-- -----------------------------------------------------------------------------
-- 4. v_ui_bundles: the screens read colour / colour_label / size / barcode.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_bundles cascade;
create or replace view public.v_ui_bundles as
  select
    b.id,
    b.order_id,
    b.op_code,
    b.op_code                            as code,
    b.op_code                            as barcode,
    b.quantity,
    b.color,
    b.color                              as colour,
    b.color                              as colour_label,
    b.size,
    b.status,
    b.created_at,
    o.code                               as order_code,
    o.model,
    o.model                              as model_name,
    c.name                               as customer_name,
    coalesce(cur.stage_code, first_stage.stage_code) as current_stage,
    coalesce(cur.name_ar, first_stage.name_ar)       as current_stage_name,
    exists (select 1 from public.work_assignments wa
             where wa.bundle_id = b.id and wa.status = 'open') as assigned
  from public.bundles b
  join public.production_orders o on o.id = b.order_id
  join public.customers c on c.id = o.customer_id
  left join lateral (
    select s.stage_code, s.name_ar
    from public.production_order_stages s
    where s.order_id = b.order_id
      and not exists (
        select 1 from public.work_receipts wr
        join public.work_assignments wa on wa.id = wr.assignment_id
        where wa.bundle_id = b.id and wa.stage_code = s.stage_code
          and wr.accepted > 0)
    order by s.seq
    limit 1
  ) cur on true
  left join lateral (
    select s.stage_code, s.name_ar
    from public.production_order_stages s
    where s.order_id = b.order_id order by s.seq limit 1
  ) first_stage on true;

-- -----------------------------------------------------------------------------
-- 5. The same posture as 0019/0025: every view runs as the caller, so
--    row-level security still applies.
-- -----------------------------------------------------------------------------
alter view public.v_ui_orders        set (security_invoker = true);
alter view public.v_ui_order_stages  set (security_invoker = true);
alter view public.v_ui_bundles       set (security_invoker = true);

grant select on public.v_ui_orders, public.v_ui_order_stages, public.v_ui_bundles
  to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 6. v_ui_assignments — the worker screen reads the old flat shape.
--
-- The old program kept the hand-over and the receipt on one row
-- (received_at, accepted_qty, rejected_qty, rework_qty, reject_reason,
-- wage_amount). The rebuild split them: work_assignments is the hand-over and
-- work_receipts is the receipt. The worker screen still asks for the old
-- columns, so "الشغل المستلم" and the printed statement showed blanks.
--
-- This view puts the pair back together, one row per assignment, so no screen
-- changes. An assignment can carry several receipts, so the receipt side is
-- summed; received_at is the latest one.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_assignments cascade;
create or replace view public.v_ui_assignments as
  select
    wa.id,
    wa.bundle_id,
    b.order_id,
    b.op_code                            as bundle_code,
    wa.stage_code,
    s.name_ar                            as stage_name,
    wa.employee_id,
    e.full_name                          as employee_name,
    wa.quantity,
    wa.rate,
    wa.rate                              as piece_rate,
    wa.assigned_at,
    wa.status,
    wa.cancelled_reason,
    wa.created_at,
    /* الاستلام: الجدول الجديد بيسجل كل استلام في صف، فالقديم كان صف واحد.
       بنجمعهم عشان الشاشة تشوف نفس الشكل. */
    r.last_received_at                   as received_at,
    coalesce(r.accepted, 0)              as accepted_qty,
    coalesce(r.rejected, 0)              as rejected_qty,
    coalesce(r.rework, 0)                as rework_qty,
    coalesce(r.amount, 0)                as wage_amount,
    r.reject_reason,
    (r.last_received_at is not null)     as received
  from public.work_assignments wa
  join public.bundles b on b.id = wa.bundle_id
  left join public.production_order_stages s
    on s.order_id = b.order_id and s.stage_code = wa.stage_code
  left join public.employees e on e.id = wa.employee_id
  left join lateral (
    select sum(wr.accepted)::integer        as accepted,
           sum(wr.rejected)::integer        as rejected,
           sum(wr.rework)::integer          as rework,
           sum(wr.amount)                   as amount,
           max(wr.receipt_date)::timestamptz as last_received_at,
           (select string_agg(distinct rr.name_ar, '، ')
              from public.work_receipt_rejects rrj
              join public.reject_reasons rr on rr.code = rrj.reason_code
             where rrj.receipt_id = any(array_agg(wr.id))) as reject_reason
    from public.work_receipts wr
    where wr.assignment_id = wa.id
  ) r on true;

alter view public.v_ui_assignments set (security_invoker = true);
grant select on public.v_ui_assignments to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 7. v_ui_invoices — the customer screen reads `amount`; the rebuilt table
--    calls it `subtotal` and splits lines into invoice_lines.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_invoices cascade;
create or replace view public.v_ui_invoices as
  select
    i.id,
    i.code,
    i.customer_id,
    c.name                               as customer_name,
    i.order_id,
    o.code                               as order_code,
    i.invoice_date,
    i.due_date,
    i.subtotal,
    i.subtotal                           as amount,
    i.notes,
    i.status,
    i.void_reason,
    i.created_at
  from public.invoices i
  join public.customers c on c.id = i.customer_id
  left join public.production_orders o on o.id = i.order_id;

alter view public.v_ui_invoices set (security_invoker = true);
grant select on public.v_ui_invoices to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 8. v_ui_machine_maintenance — the machine screens read `done_on` and a
--    free-text part name; the table calls them `maintenance_date` and keeps
--    the note in `description`.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_machine_maintenance cascade;
create or replace view public.v_ui_machine_maintenance as
  select
    m.id,
    m.machine_id,
    m.maintenance_date,
    m.maintenance_date                   as done_on,
    m.cost,
    m.description,
    m.description                        as part,
    m.account_id,
    m.created_at
  from public.machine_maintenance m;

alter view public.v_ui_machine_maintenance set (security_invoker = true);
grant select on public.v_ui_machine_maintenance to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 9. v_ui_template_stages — the template editor reads `code`, `piece_price`,
--    `is_operations` and `is_final`; the rebuilt table calls the code
--    `stage_code`, the rate `rate`, and has no per-stage flags at all.
--
--    The flags are derived, not invented: a stage is "final" when nothing
--    depends on it, and "operations" when it is not the sewing stage. Both are
--    computed from the template itself, so the editor shows the shape the old
--    program did without storing state the rebuild never had.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_template_stages cascade;
create or replace view public.v_ui_template_stages as
  select
    t.template_id,
    t.seq,
    t.stage_code,
    t.stage_code                          as code,
    t.name_ar,
    t.rate,
    t.rate                                as piece_price,
    t.depends_on,
    not exists (
      select 1 from public.workflow_template_stages o
       where o.template_id = t.template_id
         and t.stage_code = any(o.depends_on)
    )                                     as is_final,
    (t.stage_code <> 'sew')               as is_operations
  from public.workflow_template_stages t;

alter view public.v_ui_template_stages set (security_invoker = true);
grant select on public.v_ui_template_stages to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 10. v_ui_cash gains `employee_id`.
--
-- The worker screen filters the ledger by worker. The old ledger row carried
-- employee_id; the rebuild records a salary as source_type='salary' with
-- source_id pointing at worker_payments, which holds the employee. Without
-- this the screen's filter hits a column that does not exist.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_cash cascade;
create or replace view public.v_ui_cash as
  select
    t.id,
    t.seq,
    t.account_id,
    t.transaction_date                    as txn_date,
    t.transaction_date,
    case when t.direction = 'out' then -t.amount else t.amount end as amount,
    t.direction,
    t.source_type                         as category,
    t.source_type,
    t.description,
    t.method_code,
    t.reference_no,
    t.cheque_due_date,
    t.source_id,
    t.transfer_group_id,
    t.reverses_id,
    t.idempotency_key,
    t.created_by,
    t.created_at,
    -- The customer a receipt belongs to lives on the payment, not the row.
    cp.customer_id,
    -- The worker a salary belongs to lives on the payment record, likewise.
    wp.employee_id
  from public.financial_transactions t
  left join public.customer_payments cp
    on t.source_type = 'customer_payment' and cp.id = t.source_id
  left join public.worker_payments wp
    on t.source_type = 'salary' and wp.id = t.source_id;

alter view public.v_ui_cash set (security_invoker = true);
grant select on public.v_ui_cash to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 11. v_machine_summary gains `id` and `model`.
--
-- The screen links to #machine/<id> and shows the model, but the summary view
-- only exposed machine_id and dropped model entirely, so the card linked to
-- "undefined" and the model line was always blank.
-- -----------------------------------------------------------------------------
alter table public.machines add column if not exists model text;

drop view if exists public.v_machine_summary cascade;
create or replace view public.v_machine_summary as
  select
    m.id,
    m.id                                  as machine_id,
    m.code,
    m.name,
    m.model,
    m.kind,
    m.location,
    m.is_active,
    coalesce(mt.cnt, 0)                   as maintenance_count,
    coalesce(mt.total, 0)                 as maintenance_cost,
    mt.last_on                            as last_maintenance
  from public.machines m
  left join lateral (
    select count(*)::integer as cnt,
           sum(mm.cost)      as total,
           max(mm.maintenance_date) as last_on
      from public.machine_maintenance mm
     where mm.machine_id = m.id
  ) mt on true;

alter view public.v_machine_summary set (security_invoker = true);
grant select on public.v_machine_summary to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 12. The customer screen joins balances onto customers by `customer_id`, but
--     `customer_accounts` was pointed at v_ui_customers, whose key is `id`.
--     The join therefore never matched and every balance showed blank.
--     Point it at the balances view, which is the one that has customer_id.
-- -----------------------------------------------------------------------------
-- (the mapping itself lives in db.js; the view must expose the key)

-- -----------------------------------------------------------------------------
-- 13. v_ui_bundles gains `updated_at` and `cut_date`.
--     The analytics screens window bundles by the date they were cut; the view
--     only carried created_at, so period reports silently counted nothing.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_bundles cascade;
create or replace view public.v_ui_bundles as
  select
    b.id,
    b.order_id,
    b.op_code,
    b.op_code                             as code,
    b.op_code                             as barcode,
    b.quantity,
    b.color,
    b.color                               as colour,
    coalesce(nullif(btrim(b.color), ''), '—') as colour_label,
    b.size,
    b.status,
    b.created_at,
    b.updated_at,
    b.created_at::date                    as cut_date,
    o.code                                as order_code,
    o.model                               as model,
    o.model                               as model_name,
    c.name                                as customer_name,
    cs.stage_code                         as current_stage,
    cs.name_ar                            as current_stage_name,
    exists (
      select 1 from public.work_assignments wa
       where wa.bundle_id = b.id and wa.status = 'open'
    )                                     as assigned
  from public.bundles b
  join public.production_orders o on o.id = b.order_id
  left join public.customers c on c.id = o.customer_id
  left join lateral (
    select s.stage_code, s.name_ar
      from public.production_order_stages s
     where s.order_id = b.order_id
       and not exists (
         select 1 from public.work_receipts wr
           join public.work_assignments wa on wa.id = wr.assignment_id
          where wa.bundle_id = b.id and wa.stage_code = s.stage_code
       )
     order by s.seq
     limit 1
  ) cs on true;

alter view public.v_ui_bundles set (security_invoker = true);
grant select on public.v_ui_bundles to authenticated, anon;

-- -----------------------------------------------------------------------------
-- 14. v_ui_fabric gains `colour` and `balance`.
--     The customer statement prints fabric by colour with its remaining
--     metres. The view called the same figure `meters` and had no colour
--     column at all, so the block was always blank.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_fabric cascade;
create or replace view public.v_ui_fabric as
  select
    t.customer_id,
    c.name                               as customer_name,
    t.item_id,
    i.code,
    i.name                               as item_name,
    i.name                               as colour,
    i.base_unit,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as quantity,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as meters,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as balance
  from public.inventory_transactions t
  join public.customers c on c.id = t.customer_id
  join public.items i on i.id = t.item_id
  where t.ownership = 'customer'
  group by t.customer_id, c.name, t.item_id, i.code, i.name, i.base_unit
  having sum(case when t.direction = 'in' then t.quantity else -t.quantity end) <> 0;

alter view public.v_ui_fabric set (security_invoker = true);
grant select on public.v_ui_fabric to authenticated, anon;

