-- =============================================================================
-- 0012 — RPC: production
--
-- Flow: create order (with its stage plan) → cut into bundles → assign a bundle
-- at a stage to a worker → receive the work back → close the order.
--
-- Wages accrue at receive time: accepted × stage rate. Rejected and rework
-- pieces are recorded but never paid.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_create_production_order(p, p_key)
--   p: { customer_id, model, unit_price, quantity, due_date?, notes?,
--        template_id?, stages: [{stage_code,name_ar,rate,depends_on,due_date}] }
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_production_order(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(p);
  v_prev   jsonb;
  v_row    public.production_orders;
  v_qty    integer := coalesce((p ->> 'quantity')::integer, 0);
  v_price  numeric := public.fn_money(coalesce((p ->> 'unit_price')::numeric, 0));
  v_stage  jsonb;
  v_seq    integer := 0;
begin
  perform public.fn_require('production.order.create');

  v_prev := public.fn_replay('rpc_create_production_order', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if nullif(p ->> 'customer_id', '') is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if coalesce(btrim(p ->> 'model'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'write the model');
  end if;
  if v_price < 0 then
    perform public.fn_raise('E_INVALID', 'unit price cannot be negative');
  end if;
  if v_qty <= 0 then
    perform public.fn_raise('E_INVALID', 'write the ordered quantity');
  end if;

  insert into public.production_orders
    (code, customer_id, model, unit_price, quantity, order_date, due_date,
     notes, template_id, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PO', 4),
     (p ->> 'customer_id')::uuid,
     btrim(p ->> 'model'),
     v_price, v_qty,
     current_date,
     nullif(p ->> 'due_date', '')::date,
     nullif(btrim(coalesce(p ->> 'notes', '')), ''),
     nullif(p ->> 'template_id', '')::uuid,
     p_key, v_hash, auth.uid())
  returning * into v_row;

  for v_stage in select * from jsonb_array_elements(coalesce(p -> 'stages', '[]'::jsonb))
  loop
    v_seq := v_seq + 1;
    insert into public.production_order_stages
      (order_id, seq, stage_code, name_ar, rate, depends_on, due_date)
    values
      (v_row.id, v_seq,
       v_stage ->> 'stage_code',
       coalesce(nullif(btrim(coalesce(v_stage ->> 'name_ar', '')), ''), v_stage ->> 'stage_code'),
       public.fn_money(coalesce((v_stage ->> 'rate')::numeric, 0)),
       coalesce(
         (select array_agg(value)
            from jsonb_array_elements_text(coalesce(v_stage -> 'depends_on', '[]'::jsonb)) as value),
         '{}'::text[]),
       nullif(v_stage ->> 'due_date', '')::date);
  end loop;

  perform public.fn_audit('insert', 'production_orders', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_production_order', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_cancel_production_order(p_id, p_reason, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_cancel_production_order(p_id uuid, p_reason text, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.production_orders;
  v_new public.production_orders;
begin
  perform public.fn_require('production.order.cancel');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.production_orders where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_old.status = 'cancelled' then
    perform public.fn_raise('E_ALREADY_VOID', 'this order is already cancelled');
  end if;
  if exists (select 1 from public.work_assignments wa
              join public.bundles b on b.id = wa.bundle_id
             where b.order_id = p_id and wa.status = 'open') then
    perform public.fn_raise('E_HAS_OPEN_WORK', 'there is work in progress on this order');
  end if;

  update public.production_orders set status = 'cancelled', closed_at = now()
   where id = p_id returning * into v_new;

  perform public.fn_audit('cancel', 'production_orders', p_id::text,
                          to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_execute_cutting(p_order, p_bundles, p_date, p_key)
--   p_bundles: [{ quantity, color?, code? }]
-- Bundle codes default to <order code>-<seq>.
-- -----------------------------------------------------------------------------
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

    insert into public.bundles (order_id, op_code, quantity, color, created_by)
    values (p_order, v_code, (v_b ->> 'quantity')::integer,
            nullif(btrim(coalesce(v_b ->> 'color', '')), ''), auth.uid())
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
-- rpc_assign_bundle(p_code, p_stage, p_employee, p_key)
-- Hands a bundle at a stage to a worker. The rate comes from the order plan.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_assign_bundle(
  p_code     text,
  p_stage    text,
  p_employee uuid,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_bundle public.bundles;
  v_rate   numeric;
  v_row    public.work_assignments;
begin
  perform public.fn_require('production.assignment.create');

  select * into v_bundle from public.bundles where op_code = p_code;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'bundle ' || p_code || ' not found');
  end if;

  select rate into v_rate from public.production_order_stages
   where order_id = v_bundle.order_id and stage_code = p_stage;
  if v_rate is null then
    perform public.fn_raise('E_INVALID', 'this stage is not part of the order plan');
  end if;

  if exists (select 1 from public.work_assignments
              where bundle_id = v_bundle.id and stage_code = p_stage and status = 'open') then
    perform public.fn_raise('E_ALREADY_ASSIGNED',
      'this bundle is already with a worker at this stage');
  end if;

  insert into public.work_assignments
    (bundle_id, stage_code, employee_id, quantity, rate, created_by)
  values
    (v_bundle.id, p_stage, p_employee, v_bundle.quantity, v_rate, auth.uid())
  returning * into v_row;

  update public.bundles set status = 'in_progress' where id = v_bundle.id;

  perform public.fn_audit('assign', 'work_assignments', v_row.id::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_receive_work(p_assignment, p_accepted, p_rejected, p_rework, p_date,
--                  p_reject_reasons?, p_key)
--
-- Records what came back and pays for the accepted pieces only.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_receive_work(
  p_assignment     uuid,
  p_accepted       integer,
  p_rejected       integer,
  p_rework         integer,
  p_date           date default null,
  p_reject_reasons jsonb default '[]'::jsonb,
  p_key            text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_row    public.work_receipts;
  v_total  integer;
  v_amount numeric;
  v_r      jsonb;
begin
  perform public.fn_require('production.receive');

  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;
  if v_assign.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'this assignment was already received');
  end if;

  if coalesce(p_accepted, 0) < 0 or coalesce(p_rejected, 0) < 0 or coalesce(p_rework, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'quantities cannot be negative');
  end if;

  v_total := coalesce(p_accepted, 0) + coalesce(p_rejected, 0) + coalesce(p_rework, 0);
  if v_total <> v_assign.quantity then
    perform public.fn_raise('E_QUANTITY_MISMATCH',
      'accepted + rejected + rework must equal ' || v_assign.quantity);
  end if;

  if coalesce(p_rejected, 0) > 0 and jsonb_array_length(coalesce(p_reject_reasons, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'pick a reject reason');
  end if;

  v_amount := public.fn_money(coalesce(p_accepted, 0) * coalesce(v_assign.rate, 0));

  insert into public.work_receipts
    (assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
  values
    (p_assignment, coalesce(p_accepted, 0), coalesce(p_rejected, 0),
     coalesce(p_rework, 0), v_amount, coalesce(p_date, current_date), auth.uid())
  returning * into v_row;

  for v_r in select * from jsonb_array_elements(coalesce(p_reject_reasons, '[]'::jsonb))
  loop
    if coalesce((v_r ->> 'qty')::integer, 0) > 0 then
      insert into public.work_receipt_rejects (receipt_id, reason_code, qty)
      values (v_row.id, v_r ->> 'reason_code', (v_r ->> 'qty')::integer)
      on conflict (receipt_id, reason_code)
        do update set qty = public.work_receipt_rejects.qty + excluded.qty;
    end if;
  end loop;

  update public.work_assignments set status = 'received' where id = p_assignment;

  perform public.fn_audit('receive', 'work_receipts', v_row.id::text, null, to_jsonb(v_row));
  return jsonb_build_object('id', v_row.id, 'amount', v_amount, 'bonus', 0);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_cancel_assignment(p_id, p_reason)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_cancel_assignment(p_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.work_assignments;
begin
  perform public.fn_require('production.assignment.create');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  update public.work_assignments
     set status = 'cancelled', cancelled_reason = btrim(p_reason)
   where id = p_id and status = 'open'
  returning * into v_row;

  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'no open assignment with that id');
  end if;

  update public.bundles set status = 'open'
   where id = v_row.bundle_id
     and not exists (select 1 from public.work_assignments
                      where bundle_id = v_row.bundle_id and status = 'open');

  perform public.fn_audit('cancel', 'work_assignments', p_id::text, null, to_jsonb(v_row), p_reason);
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_bundle_lookup(p_code) — the foreman's scan target.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_bundle_lookup(p_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_out jsonb;
begin
  select jsonb_build_object(
           'bundle', jsonb_build_object(
             'id', b.id, 'op_code', b.op_code, 'quantity', b.quantity,
             'color', b.color, 'status', b.status,
             'order_id', o.id, 'order_code', o.code, 'model', o.model,
             'customer', c.name),
           'stages', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'stage_code', s.stage_code, 'name_ar', s.name_ar,
                      'seq', s.seq, 'rate', s.rate) order by s.seq)
             from public.production_order_stages s where s.order_id = o.id), '[]'::jsonb))
    into v_out
    from public.bundles b
    join public.production_orders o on o.id = b.order_id
    join public.customers c on c.id = o.customer_id
   where b.op_code = p_code;

  if v_out is null then
    perform public.fn_raise('E_NOT_FOUND', 'code ' || p_code || ' not found');
  end if;

  return v_out;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_open_work(p_status) — assignments the foreman can still act on.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_open_work(p_status text default null)
returns table (
  assignment_id uuid, bundle_code text, stage_code text, employee text,
  employee_id uuid, quantity integer, rate numeric, assigned_at timestamptz,
  status text, order_code text
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select wa.id, b.op_code, wa.stage_code, e.full_name, wa.employee_id,
         wa.quantity, wa.rate, wa.assigned_at, wa.status, o.code
  from public.work_assignments wa
  join public.bundles b on b.id = wa.bundle_id
  join public.production_orders o on o.id = b.order_id
  join public.employees e on e.id = wa.employee_id
  where (p_status is null or wa.status = p_status)
  order by wa.assigned_at desc;
$$;

-- -----------------------------------------------------------------------------
-- rpc_close_production_order(p_id, p_key)
-- Only allowed when every stage has accepted its full quantity.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_close_production_order(p_id uuid, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order public.production_orders;
  v_new   public.production_orders;
  v_stage record;
begin
  perform public.fn_require('production.order.edit');

  select * into v_order from public.production_orders where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_order.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'only open orders can be closed');
  end if;

  for v_stage in
    select s.stage_code, s.name_ar,
           coalesce(sum(wr.accepted), 0) as accepted
      from public.production_order_stages s
      left join public.work_assignments wa
             on wa.stage_code = s.stage_code
            and wa.bundle_id in (select id from public.bundles where order_id = p_id)
      left join public.work_receipts wr on wr.assignment_id = wa.id
     where s.order_id = p_id
     group by s.stage_code, s.name_ar
  loop
    if v_stage.accepted < v_order.quantity then
      perform public.fn_raise('E_STAGE_INCOMPLETE',
        'stage ' || v_stage.name_ar || ' is not finished yet');
    end if;
  end loop;

  update public.production_orders
     set status = 'completed', closed_at = now()
   where id = p_id
  returning * into v_new;

  perform public.fn_audit('close', 'production_orders', p_id::text,
                          to_jsonb(v_order), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_create_delivery(p_order, p_quantity, p_date, p_notes, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_delivery(
  p_order    uuid,
  p_quantity integer,
  p_date     date default null,
  p_notes    text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order     public.production_orders;
  v_row       public.deliveries;
  v_delivered integer;
  v_finished  integer;
begin
  perform public.fn_require('production.delivery.create');

  select * into v_order from public.production_orders where id = p_order;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if coalesce(p_quantity, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
  end if;

  select coalesce(sum(accepted), 0) into v_finished
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles b on b.id = wa.bundle_id
   where b.order_id = p_order
     and wa.stage_code = (select stage_code from public.production_order_stages
                           where order_id = p_order order by seq desc limit 1);

  select coalesce(sum(quantity), 0) into v_delivered
    from public.deliveries where order_id = p_order;

  if v_delivered + p_quantity > v_finished then
    perform public.fn_raise('E_INVALID', 'cannot deliver more than the finished quantity');
  end if;

  insert into public.deliveries (order_id, code, quantity, delivery_date, notes, created_by)
  values (p_order, public.fn_next_code('DLV'), p_quantity,
          coalesce(p_date, current_date), nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  returning * into v_row;

  perform public.fn_audit('insert', 'deliveries', v_row.id::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_my_work() — what the signed-in worker can claim or submit.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_my_work()
returns table (
  assignment_id uuid, bundle_code text, stage_code text, stage_name text,
  quantity integer, rate numeric, status text, order_code text
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select wa.id, b.op_code, wa.stage_code, s.name_ar, wa.quantity, wa.rate,
         wa.status, o.code
  from public.work_assignments wa
  join public.bundles b on b.id = wa.bundle_id
  join public.production_orders o on o.id = b.order_id
  left join public.production_order_stages s
         on s.order_id = o.id and s.stage_code = wa.stage_code
  where wa.employee_id = (select employee_id from public.profiles where id = auth.uid())
  order by wa.assigned_at desc;
$$;
