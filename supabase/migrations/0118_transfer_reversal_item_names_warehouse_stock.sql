-- ============================================================================
-- 0118 — إلغاء التحويل المخزني، منع تكرار أسماء الأصناف، ورصيد كل مخزن
-- ============================================================================
begin;

create index if not exists inventory_transactions_transfer_group_idx
  on public.inventory_transactions (transfer_group_id);

-- ---------------------------------------------------------------------- transfer reversal
create or replace function public.rpc_void_stock_transfer(
  p_group uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('group', p_group, 'reason', p_reason));
  v_prev jsonb;
  v_out public.inventory_transactions;
  v_in public.inventory_transactions;
  v_legs integer;
  v_new_group uuid := gen_random_uuid();
  v_avail numeric;
  v_result jsonb;
begin
  perform public.fn_require('inventory.reverse');
  if p_group is null then
    perform public.fn_raise('E_REQUIRED', 'pick a transfer');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a reason of at least 3 characters');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_void_stock_transfer'), hashtext(p_key));
  end if;

  select count(*) into v_legs
    from public.inventory_transactions
   where transfer_group_id = p_group and txn_type = 'transfer';
  if v_legs <> 2 then
    perform public.fn_raise('E_NOT_FOUND', 'a complete two-leg transfer was not found');
  end if;

  select * into v_out
    from public.inventory_transactions
   where transfer_group_id = p_group and txn_type = 'transfer' and direction = 'out'
   for update;
  select * into v_in
    from public.inventory_transactions
   where transfer_group_id = p_group and txn_type = 'transfer' and direction = 'in'
   for update;

  v_prev := public.fn_replay('rpc_void_stock_transfer', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_out.id is null or v_in.id is null
     or v_out.source_type <> 'transfer' or v_in.source_type <> 'transfer'
     or v_out.reverses_id is not null or v_in.reverses_id is not null then
    perform public.fn_raise('E_INVALID_TRANSFER', 'the transfer legs are not reversible');
  end if;

  if exists (select 1 from public.inventory_transactions
              where reverses_id in (v_out.id, v_in.id)) then
    perform public.fn_raise('E_ALREADY_REVERSED', 'this transfer was already reversed');
  end if;
  if v_out.item_id <> v_in.item_id
     or abs(v_out.quantity - v_in.quantity) > 0.000000001
     or v_out.warehouse_id = v_in.warehouse_id then
    perform public.fn_raise('E_INVALID_TRANSFER', 'the transfer legs do not match');
  end if;

  perform public.fn_lock_stock(v_in.item_id, 'factory', null);
  select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
    into v_avail
    from public.inventory_transactions t
   where t.item_id = v_in.item_id
     and t.warehouse_id = v_in.warehouse_id
     and t.ownership = 'factory'
     and t.customer_id is null;
  if v_in.quantity > v_avail + 0.000000001 then
    perform public.fn_raise('E_INSUFFICIENT_STOCK',
      'cannot void the transfer: part of the transferred quantity was already consumed');
  end if;

  insert into public.inventory_transactions
    (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
     unit_cost, ownership, source_type, source_id, reverses_id, transfer_group_id,
     notes, idempotency_key, created_by)
  values
    (current_date, 'transfer', 'out', v_in.item_id, v_in.warehouse_id, v_in.quantity,
     v_in.unit, v_in.unit_cost, v_in.ownership, 'reversal', p_group, v_in.id,
     v_new_group, btrim(p_reason),
     case when p_key is null or p_key = '' then null else p_key || ':out' end,
     auth.uid());

  insert into public.inventory_transactions
    (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
     unit_cost, ownership, source_type, source_id, reverses_id, transfer_group_id,
     notes, idempotency_key, created_by)
  values
    (current_date, 'transfer', 'in', v_out.item_id, v_out.warehouse_id, v_out.quantity,
     v_out.unit, v_out.unit_cost, v_out.ownership, 'reversal', p_group, v_out.id,
     v_new_group, btrim(p_reason),
     case when p_key is null or p_key = '' then null else p_key || ':in' end,
     auth.uid());

  v_result := jsonb_build_object(
    'transfer_group_id', p_group,
    'reversal_group_id', v_new_group,
    'item_id', v_out.item_id,
    'quantity', v_out.quantity,
    'from_warehouse_id', v_out.warehouse_id,
    'to_warehouse_id', v_in.warehouse_id);
  perform public.fn_audit('insert', 'inventory_transactions', v_new_group::text, null, v_result);
  perform public.fn_remember('rpc_void_stock_transfer', p_key, v_hash, v_result);
  return v_result;
end;
$$;

revoke all on function public.rpc_void_stock_transfer(uuid, text, text) from public, anon;
grant execute on function public.rpc_void_stock_transfer(uuid, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------- item names
create index if not exists items_name_type_key_idx
  on public.items (lower(btrim(name)), lower(btrim(coalesce(fabric_type, ''))));

create or replace function public.fn_items_name_guard()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_name text := lower(btrim(coalesce(new.name, '')));
  v_type text := lower(btrim(coalesce(new.fabric_type, '')));
begin
  perform pg_advisory_xact_lock(hashtext('items_name'), hashtext(v_name || '|' || v_type));
  if exists (
    select 1 from public.items
     where id <> new.id
       and lower(btrim(name)) = v_name
       and lower(btrim(coalesce(fabric_type, ''))) = v_type
  ) then
    perform public.fn_raise('E_DUPLICATE', 'an item with the same name and type already exists');
  end if;
  return new;
end;
$$;

drop trigger if exists items_name_guard on public.items;
create trigger items_name_guard
  before insert or update of name, fabric_type on public.items
  for each row execute function public.fn_items_name_guard();

revoke all on function public.fn_items_name_guard() from public, anon;
grant execute on function public.fn_items_name_guard() to service_role;

create or replace function public.fn_fabric_item(p_name text, p_type text, p_unit text default 'متر')
returns public.items
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
  v_type text := nullif(btrim(coalesce(p_type, '')), '');
  v_item public.items;
begin
  if v_name = '' then
    perform public.fn_raise('E_REQUIRED', 'write the fabric colour');
  end if;

  perform pg_advisory_xact_lock(
    hashtext('items_name'),
    hashtext(lower(v_name) || '|' || lower(coalesce(v_type, ''))));

  select * into v_item
    from public.items
   where lower(btrim(name)) = lower(v_name)
     and (
          (v_type is null and nullif(btrim(fabric_type), '') is null)
       or (v_type is not null and lower(btrim(fabric_type)) = lower(v_type))
     )
   limit 1;

  if found then
    return v_item;
  end if;

  insert into public.items (code, name, category, base_unit, fabric_type, created_by)
  values (public.fn_next_code('ITM'), v_name, 'fabric',
          coalesce(nullif(btrim(coalesce(p_unit, '')), ''), 'متر'),
          v_type, auth.uid())
  returning * into v_item;

  return v_item;
end;
$$;

-- ---------------------------------------------------------------------- per-warehouse stock
create or replace view public.v_ui_stock_by_warehouse as
with bal as (
  select t.item_id, t.warehouse_id,
         sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as quantity
    from public.inventory_transactions t
   where t.ownership = 'factory' and t.customer_id is null
   group by t.item_id, t.warehouse_id
), last_in as (
  select distinct on (t.item_id, t.warehouse_id)
         t.item_id, t.warehouse_id, t.unit_cost
    from public.inventory_transactions t
   where t.direction = 'in'
     and t.ownership = 'factory'
     and t.customer_id is null
     and t.unit_cost is not null
     and not exists (select 1 from public.inventory_transactions r where r.reverses_id = t.id)
   order by t.item_id, t.warehouse_id, t.transaction_date desc, t.created_at desc
)
select i.id as item_id,
       i.code,
       i.name,
       i.category,
       i.base_unit,
       w.id as warehouse_id,
       w.code as warehouse_code,
       w.name as warehouse_name,
       w.kind as warehouse_kind,
       b.quantity,
       li.unit_cost as last_cost,
       i.min_quantity,
       (b.quantity <= i.min_quantity) as low,
       public.fn_money(b.quantity * coalesce(li.unit_cost, 0)) as value
  from bal b
  join public.items i on i.id = b.item_id
  join public.warehouses w on w.id = b.warehouse_id
  left join last_in li on li.item_id = b.item_id and li.warehouse_id = b.warehouse_id
 where i.is_active
   and i.category <> 'fabric'
   and b.quantity <> 0;

alter view public.v_ui_stock_by_warehouse set (security_invoker = true);
grant select on public.v_ui_stock_by_warehouse to authenticated;

-- ---------------------------------------------------------------------- movements view
create or replace view public.v_ui_stock_moves as
select t.id,
       t.seq,
       t.transaction_date as txn_date,
       t.transaction_date,
       t.txn_type as movement,
       t.txn_type,
       t.direction,
       case when t.direction = 'out' then -t.quantity else t.quantity end as quantity,
       t.item_id,
       t.warehouse_id,
       t.unit,
       t.ownership,
       t.customer_id,
       t.production_order_id,
       t.unit_cost,
       t.source_type,
       t.source_id,
       t.notes,
       t.reverses_id,
       t.created_at,
       t.transfer_group_id,
       exists (select 1 from public.inventory_transactions r where r.reverses_id = t.id) as reversed
  from public.inventory_transactions t;

alter view public.v_ui_stock_moves set (security_invoker = true);
grant select on public.v_ui_stock_moves to authenticated;

commit;
