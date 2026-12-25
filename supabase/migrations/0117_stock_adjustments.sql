-- ============================================================================
-- 0117 — تسوية المخزون والرصيد الافتتاحي
--
-- مستند مستقل لكل تسوية، بسطور قابلة للزيادة أو النقص. الرصيد الافتتاحي
-- نوع خاص لا يقبل النقص. التسوية لا تمس الخزنة ولا حساب المورد: هي تصحيح
-- كمية مخزنية فقط، وتُلغى بعكس حركاتها.
-- ============================================================================
begin;

create table if not exists public.stock_adjustments (
  id               uuid primary key default gen_random_uuid(),
  code             text not null unique,
  adjustment_date  date not null default current_date,
  kind             text not null check (kind in ('opening', 'adjustment')),
  reason           text not null,
  status           text not null default 'active' check (status in ('active', 'void')),
  void_reason      text,
  lines_count      integer not null default 0,
  idempotency_key  text,
  request_hash     text,
  created_by       uuid,
  created_at       timestamptz not null default now()
);

create index if not exists stock_adjustments_date_idx on public.stock_adjustments (adjustment_date);
create index if not exists stock_adjustments_kind_idx on public.stock_adjustments (kind);

create table if not exists public.stock_adjustment_lines (
  id             uuid primary key default gen_random_uuid(),
  adjustment_id  uuid not null references public.stock_adjustments (id) on delete cascade,
  item_id        uuid not null references public.items (id),
  warehouse_id   uuid not null references public.warehouses (id),
  quantity       numeric not null check (quantity <> 0),
  unit           text not null,
  unit_cost      numeric(14,2) not null default 0 check (unit_cost >= 0),
  notes          text
);

create index if not exists stock_adjustment_lines_adjustment_idx on public.stock_adjustment_lines (adjustment_id);
create index if not exists stock_adjustment_lines_item_idx on public.stock_adjustment_lines (item_id);

alter table public.stock_adjustments enable row level security;
alter table public.stock_adjustment_lines enable row level security;
drop policy if exists read_stock_adjustments on public.stock_adjustments;
create policy read_stock_adjustments on public.stock_adjustments
  for select using (public.has_permission('inventory.view'));
drop policy if exists read_stock_adjustment_lines on public.stock_adjustment_lines;
create policy read_stock_adjustment_lines on public.stock_adjustment_lines
  for select using (public.has_permission('inventory.view'));
grant select on public.stock_adjustments to authenticated;
grant select on public.stock_adjustment_lines to authenticated;

create or replace view public.v_ui_stock_adjustments as
select a.id,
       a.code,
       a.adjustment_date,
       a.kind,
       a.reason,
       a.status,
       a.void_reason,
       a.lines_count,
       coalesce(sum(l.quantity), 0) as net_quantity,
       coalesce(sum(l.quantity * l.unit_cost), 0) as value_delta,
       a.created_at
  from public.stock_adjustments a
  left join public.stock_adjustment_lines l on l.adjustment_id = a.id
 group by a.id, a.code, a.adjustment_date, a.kind, a.reason, a.status,
          a.void_reason, a.lines_count, a.created_at;

alter view public.v_ui_stock_adjustments set (security_invoker = true);
grant select on public.v_ui_stock_adjustments to authenticated;

create or replace function public.rpc_adjust_stock(
  p_date date,
  p_kind text,
  p_lines jsonb,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
                   'date', p_date, 'kind', p_kind, 'lines', p_lines, 'reason', p_reason));
  v_prev jsonb;
  v_adj public.stock_adjustments;
  v_line jsonb;
  v_item public.items;
  v_wh public.warehouses;
  v_qty numeric;
  v_cost numeric;
  v_avail numeric;
  v_line_no integer := 0;
  v_txn_type text;
  v_source_type text;
begin
  perform public.fn_require('inventory.adjust');

  if p_kind not in ('opening', 'adjustment') then
    perform public.fn_raise('E_INVALID', 'kind must be opening or adjustment');
  end if;
  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a reason of at least 3 characters');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_adjust_stock'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_adjust_stock', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.stock_adjustments
    (code, adjustment_date, kind, reason, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('ADJ'), p_date, p_kind, btrim(p_reason), p_key, v_hash, auth.uid())
  returning * into v_adj;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    if nullif(v_line ->> 'item_id', '') is null
       or nullif(v_line ->> 'warehouse_id', '') is null then
      perform public.fn_raise('E_REQUIRED', 'pick an item and a warehouse on every row');
    end if;
    v_qty := coalesce((v_line ->> 'quantity')::numeric, 0);
    if v_qty = 0 then
      perform public.fn_raise('E_INVALID', 'quantity cannot be zero');
    end if;
    if p_kind = 'opening' and v_qty < 0 then
      perform public.fn_raise('E_INVALID', 'opening balance cannot be negative');
    end if;

    select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;
    select * into v_wh from public.warehouses where id = (v_line ->> 'warehouse_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'warehouse not found');
    end if;
    if not v_wh.is_active or v_wh.kind not in ('factory_consumables', 'finished_goods') then
      perform public.fn_raise('E_INVALID', 'the warehouse must be an active factory warehouse');
    end if;
    if exists (select 1 from public.stock_adjustment_lines
                where adjustment_id = v_adj.id
                  and item_id = v_item.id
                  and warehouse_id = v_wh.id) then
      perform public.fn_raise('E_INVALID', 'duplicate item and warehouse in one adjustment');
    end if;

    v_cost := public.fn_money(coalesce((v_line ->> 'unit_cost')::numeric, 0));
    if v_cost < 0 then
      perform public.fn_raise('E_INVALID', 'unit cost cannot be negative');
    end if;
    if v_cost = 0 then
      select t.unit_cost into v_cost
        from public.inventory_transactions t
       where t.item_id = v_item.id
         and t.direction = 'in'
         and t.unit_cost is not null
         and not exists (select 1 from public.inventory_transactions r where r.reverses_id = t.id)
       order by t.transaction_date desc, t.created_at desc
       limit 1;
      v_cost := public.fn_money(coalesce(v_cost, 0));
    end if;

    perform public.fn_lock_stock(v_item.id, 'factory', null);

    if v_qty < 0 then
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_item.id
         and t.warehouse_id = v_wh.id
         and t.ownership = 'factory'
         and t.customer_id is null;
      if abs(v_qty) > v_avail + 0.000000001 then
        perform public.fn_raise('E_INSUFFICIENT_STOCK',
          'requested quantity of ' || v_item.name || ' is more than the balance');
      end if;
    end if;

    v_txn_type := case when p_kind = 'opening' then 'opening' else 'adjustment' end;
    v_source_type := case when p_kind = 'opening' then 'opening' else 'manual' end;

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, source_type, source_id, notes, idempotency_key, created_by)
    values
      (p_date, v_txn_type, case when v_qty > 0 then 'in' else 'out' end,
       v_item.id, v_wh.id, abs(v_qty), v_item.base_unit, v_cost, 'factory',
       v_source_type, v_adj.id,
       coalesce(nullif(btrim(coalesce(v_line ->> 'notes', '')), ''), btrim(p_reason)),
       case when p_key is null or p_key = '' then null else p_key || ':l' || v_line_no end,
       auth.uid());

    insert into public.stock_adjustment_lines
      (adjustment_id, item_id, warehouse_id, quantity, unit, unit_cost, notes)
    values
      (v_adj.id, v_item.id, v_wh.id, v_qty, v_item.base_unit, v_cost,
       nullif(btrim(coalesce(v_line ->> 'notes', '')), ''));

    update public.stock_adjustments
       set lines_count = lines_count + 1
     where id = v_adj.id;
  end loop;

  select * into v_adj from public.stock_adjustments where id = v_adj.id;
  perform public.fn_audit('insert', 'stock_adjustments', v_adj.id::text, null, to_jsonb(v_adj));
  perform public.fn_remember('rpc_adjust_stock', p_key, v_hash, to_jsonb(v_adj));
  return to_jsonb(v_adj);
end;
$$;

create or replace function public.rpc_void_stock_adjustment(
  p_id uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id', p_id, 'reason', p_reason));
  v_prev jsonb;
  v_adj public.stock_adjustments;
  v_inv public.inventory_transactions;
  v_avail numeric;
  v_count integer := 0;
  v_result jsonb;
begin
  perform public.fn_require('inventory.reverse');
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a reason of at least 3 characters');
  end if;

  select * into v_adj from public.stock_adjustments where id = p_id for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'stock adjustment not found');
  end if;
  v_prev := public.fn_replay('rpc_void_stock_adjustment', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;
  if v_adj.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this adjustment is already void');
  end if;

  for v_inv in
    select * from public.inventory_transactions
     where source_type in ('opening', 'manual') and source_id = p_id
     order by direction desc, id for update
  loop
    if exists (select 1 from public.inventory_transactions where reverses_id = v_inv.id) then
      perform public.fn_raise('E_ALREADY_REVERSED', 'an adjustment movement was already reversed');
    end if;

    if v_inv.direction = 'in' then
      perform public.fn_lock_stock(v_inv.item_id, 'factory', null);
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_inv.item_id
         and t.warehouse_id = v_inv.warehouse_id
         and t.ownership = 'factory'
         and t.customer_id is null;
      if v_inv.quantity > v_avail + 0.000000001 then
        perform public.fn_raise('E_INSUFFICIENT_STOCK',
          'cannot void the adjustment: part of the added stock was already consumed');
      end if;
    end if;

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, source_type, source_id, reverses_id, notes, created_by)
    values
      (current_date, 'adjustment',
       case when v_inv.direction = 'in' then 'out' else 'in' end,
       v_inv.item_id, v_inv.warehouse_id, v_inv.quantity, v_inv.unit,
       v_inv.unit_cost, v_inv.ownership, 'reversal', p_id, v_inv.id,
       btrim(p_reason), auth.uid());
    v_count := v_count + 1;
  end loop;

  if v_count = 0 then
    perform public.fn_raise('E_MISSING_INVENTORY_MOVEMENT',
      'the adjustment has no stock movements to reverse');
  end if;

  update public.stock_adjustments
     set status = 'void', void_reason = btrim(p_reason)
   where id = p_id
   returning * into v_adj;

  v_result := to_jsonb(v_adj) || jsonb_build_object('reversed_movements', v_count);
  perform public.fn_audit('void', 'stock_adjustments', p_id::text, null, to_jsonb(v_adj), p_reason);
  perform public.fn_remember('rpc_void_stock_adjustment', p_key, v_hash, v_result);
  return v_result;
end;
$$;

revoke all on function public.rpc_adjust_stock(date, text, jsonb, text, text) from public, anon;
grant execute on function public.rpc_adjust_stock(date, text, jsonb, text, text) to authenticated, service_role;
revoke all on function public.rpc_void_stock_adjustment(uuid, text, text) from public, anon;
grant execute on function public.rpc_void_stock_adjustment(uuid, text, text) to authenticated, service_role;

commit;
