-- 0069 — Keep stock balances warehouse-specific and guard transfers/returns.
begin;

create or replace function public.rpc_move_stock(
  p_item uuid,
  p_from uuid,
  p_to uuid,
  p_quantity numeric,
  p_date date,
  p_notes text default null,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_group uuid := gen_random_uuid();
  v_item public.items;
  v_from_kind text;
  v_to_kind text;
  v_available numeric;
  v_hash text;
  v_prev jsonb;
  v_result jsonb;
  v_date date := coalesce(p_date, current_date);
  v_notes text := nullif(btrim(coalesce(p_notes, '')), '');
begin
  perform public.fn_require('inventory.transfer');

  if coalesce(p_quantity, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
  end if;
  if p_from is null or p_to is null then
    perform public.fn_raise('E_REQUIRED', 'pick both warehouses');
  end if;
  if p_from = p_to then
    perform public.fn_raise('E_INVALID', 'pick two different warehouses');
  end if;
  if p_item is null then
    perform public.fn_raise('E_REQUIRED', 'pick an item');
  end if;

  v_hash := public.fn_request_hash(jsonb_build_object(
    'item', p_item, 'from', p_from, 'to', p_to,
    'quantity', p_quantity, 'date', v_date, 'notes', v_notes
  ));

  -- Serialize identical retries before replay lookup, then serialize stock
  -- movements for this item/ownership before reading the source balance.
  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_move_stock'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_move_stock', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_item from public.items where id = p_item;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'item not found');
  end if;

  select kind into v_from_kind
    from public.warehouses
   where id = p_from and is_active;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'source warehouse not found or inactive');
  end if;

  select kind into v_to_kind
    from public.warehouses
   where id = p_to and is_active;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'destination warehouse not found or inactive');
  end if;

  if v_from_kind not in ('factory_consumables', 'finished_goods')
     or v_to_kind not in ('factory_consumables', 'finished_goods') then
    perform public.fn_raise(
      'E_WAREHOUSE_KIND_MISMATCH',
      'factory stock can only be transferred between factory warehouses'
    );
  end if;

  perform public.fn_lock_stock(p_item, 'factory', null);

  select coalesce(sum(case when direction = 'in' then quantity else -quantity end), 0)
    into v_available
    from public.inventory_transactions
   where item_id = p_item and warehouse_id = p_from
     and ownership = 'factory' and customer_id is null;

  if p_quantity > v_available + 1e-9 then
    perform public.fn_raise(
      'E_INSUFFICIENT_STOCK',
      'requested quantity exceeds source warehouse balance'
    );
  end if;

  insert into public.inventory_transactions
    (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
     ownership, source_type, transfer_group_id, notes, idempotency_key,
     request_hash, created_by)
  values
    (v_date, 'transfer', 'out', p_item, p_from, p_quantity,
     v_item.base_unit, 'factory', 'transfer', v_group, v_notes,
     case when nullif(p_key, '') is null then null else p_key || ':out' end,
     v_hash, auth.uid());

  insert into public.inventory_transactions
    (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
     ownership, source_type, transfer_group_id, notes, idempotency_key,
     request_hash, created_by)
  values
    (v_date, 'transfer', 'in', p_item, p_to, p_quantity,
     v_item.base_unit, 'factory', 'transfer', v_group, v_notes,
     case when nullif(p_key, '') is null then null else p_key || ':in' end,
     v_hash, auth.uid());

  perform public.fn_audit('transfer', 'inventory_transactions', p_item::text, null,
    jsonb_build_object('quantity', p_quantity, 'group', v_group));

  v_result := jsonb_build_object('transfer_group_id', v_group);
  perform public.fn_remember('rpc_move_stock', p_key, v_hash, v_result);
  return v_result;
end;
$$;

create or replace function public.rpc_issue_supplies(
  p_order uuid,
  p_date  date,
  p_lines jsonb,
  p_notes text default null,
  p_key   text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                      'order', p_order, 'date', p_date, 'lines', p_lines));
  v_prev    jsonb;
  v_line    jsonb;
  v_item    public.items;
  v_qty     numeric;
  v_owner   text;
  v_cust    uuid;
  v_avail   numeric;
  v_used    jsonb := '{}'::jsonb;
  v_wh      uuid;
  v_count   integer := 0;
begin
  perform public.fn_require('inventory.issue');

  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'pick a date');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  if p_key is not null and p_key <> '' then
    select jsonb_build_object('id', t.id) into v_prev
      from public.inventory_transactions t
     where t.idempotency_key = p_key limit 1;
    if v_prev is not null then
      return v_prev;
    end if;
  end if;

  if p_order is not null then
    select customer_id into v_cust from public.production_orders where id = p_order;
  end if;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty := coalesce((v_line ->> 'quantity')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;
    if nullif(v_line ->> 'item_id', '') is null then
      perform public.fn_raise('E_REQUIRED', 'pick an item on every line');
    end if;

    select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;

    v_owner := coalesce(nullif(v_line ->> 'owner', ''), 'factory');

    perform public.fn_lock_stock(v_item.id, v_owner, v_cust);

    if v_owner = 'customer' then
      if v_cust is null then
        perform public.fn_raise('E_INVALID', 'customer stock needs an order');
      end if;
      v_wh := public.fn_warehouse_for('customer_fabric');
      select coalesce(sum(case when direction = 'in' then quantity else -quantity end), 0)
        into v_avail
        from public.inventory_transactions
       where item_id = v_item.id and warehouse_id = v_wh
         and ownership = 'customer' and customer_id = v_cust;
    else
      v_wh := public.fn_warehouse_for('factory_consumables');
      select coalesce(sum(case when direction = 'in' then quantity else -quantity end), 0)
        into v_avail
        from public.inventory_transactions
       where item_id = v_item.id and warehouse_id = v_wh
         and ownership = 'factory' and customer_id is null;
    end if;

    v_avail := v_avail - coalesce((v_used ->> v_item.id::text)::numeric, 0);

    if v_qty > v_avail + 1e-9 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'requested quantity of ' || v_item.name || ' is more than the balance');
    end if;

    v_used := jsonb_set(v_used, array[v_item.id::text],
                        to_jsonb(coalesce((v_used ->> v_item.id::text)::numeric, 0) + v_qty));

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       ownership, customer_id, production_order_id, source_type, notes,
       idempotency_key, created_by)
    values
      (p_date, 'issue', 'out', v_item.id, v_wh, v_qty, v_item.base_unit,
       v_owner,
       case when v_owner = 'customer' then v_cust end,
       p_order, 'production', nullif(btrim(coalesce(p_notes, '')), ''),
       case when p_key is null then null else p_key || ':' || v_count end, auth.uid());

    v_count := v_count + 1;
  end loop;

  perform public.fn_audit('insert', 'inventory_transactions', p_order::text, null,
                          jsonb_build_object('lines', v_count));
  return jsonb_build_object('lines', v_count);
end;
$$;

create or replace function public.rpc_return_customer_fabric(
  p_customer uuid,
  p_date     date,
  p_lines    jsonb,
  p_notes    text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_move  public.fabric_movements;
  v_wh    uuid := public.fn_warehouse_for('customer_fabric');
  v_line  jsonb;
  v_item  public.items;
  v_qty   numeric;
  v_avail numeric;
  v_used  jsonb := '{}'::jsonb;
  v_count integer := 0;
  v_item_id uuid;
  v_type  text;
begin
  perform public.fn_require('inventory.return');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'pick a date');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, created_by)
  values
    ('return', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''), p_key, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    /* The warehouse screen sends a colour (and now a type), not an item id. */
    if nullif(v_line ->> 'item_id', '') is null then
      v_type := nullif(btrim(coalesce(v_line ->> 'fabric_type', '')), '');
      select id into v_item_id from public.items
       where lower(btrim(name)) = lower(btrim(coalesce(v_line ->> 'color', '')))
         and (
              (v_type is null and nullif(btrim(fabric_type), '') is null)
           or (v_type is not null and lower(btrim(fabric_type)) = lower(v_type))
         )
       limit 1;
      if v_item_id is null then
        perform public.fn_raise('E_NOT_FOUND',
          'the customer has no fabric in ' || coalesce(v_line ->> 'color', ''));
      end if;
      v_line := v_line || jsonb_build_object('item_id', v_item_id);
    end if;

    if nullif(v_line ->> 'item_id', '') is null then
      perform public.fn_raise('E_REQUIRED', 'pick an item on every line');
    end if;

    select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;

    -- Serialize customer returns with each other and with customer-stock issues.
    perform public.fn_lock_stock(v_item.id, 'customer', p_customer);

    select coalesce(sum(case when direction = 'in' then quantity else -quantity end), 0)
      into v_avail
      from public.inventory_transactions
     where item_id = v_item.id and warehouse_id = v_wh
       and ownership = 'customer' and customer_id = p_customer;

    v_avail := v_avail - coalesce((v_used ->> v_item.id::text)::numeric, 0);
    if v_qty > v_avail + 1e-9 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'the customer does not have that much ' || v_item.name);
    end if;
    v_used := jsonb_set(v_used, array[v_item.id::text],
                        to_jsonb(coalesce((v_used ->> v_item.id::text)::numeric, 0) + v_qty));

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       ownership, customer_id, source_type, source_id, created_by)
    values
      (p_date, 'return', 'out', v_item.id, v_wh, v_qty, v_item.base_unit,
       'customer', p_customer, 'customer_return', v_move.id, auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters, color)
    values (v_move.id, v_item.id, v_qty, v_item.name);

    v_count := v_count + 1;
  end loop;

  perform public.fn_audit('return', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', v_count));
  return jsonb_build_object('id', v_move.id, 'lines', v_count);
end;
$$;

commit;
