-- =============================================================================
-- 0011 — RPC: inventory
--
-- Two stocks live side by side and must never mix:
--   factory stock   ownership='factory'   — bought by the factory
--   customer stock  ownership='customer'  — supplied by a customer, usable only
--                                           on that customer's orders
-- Every function here writes inventory_transactions rows and nothing else, so
-- the ledger stays the single source of truth for quantities.
-- =============================================================================

-- Resolve the warehouse for a given ownership.
create or replace function public.fn_warehouse_for(p_kind text)
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select id from public.warehouses
   where kind = p_kind and is_active
   order by created_at
   limit 1;
$$;

-- Current on-hand quantity for one item under one ownership.
create or replace function public.fn_on_hand(
  p_item     uuid,
  p_owner    text default 'factory',
  p_customer uuid default null
)
returns numeric
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
  from public.inventory_transactions t
  where t.item_id = p_item
    and t.ownership = p_owner
    and (p_customer is null or t.customer_id = p_customer);
$$;

-- -----------------------------------------------------------------------------
-- rpc_receive_customer_supplies(p_customer, p_date, p_lines, p_order, p_notes, p_key)
--
-- p_lines: [{ item_id?, name?, unit?, quantity?, meters?, color? }]
--   item_id given  -> use that item and its base_unit
--   name given     -> find by name, else create a customer-supplied item
--   meters is accepted as an alias for quantity: the warehouse screen sends
--   fabric in metres and only ever sends a colour, never an item.
--
-- Customer supplies are never valued: no cost, no financial movement.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_receive_customer_supplies(
  p_customer uuid,
  p_date     date,
  p_lines    jsonb,
  p_order    uuid default null,
  p_notes    text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash  text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'date', p_date,
                    'lines', p_lines, 'order', p_order));
  v_move  public.fabric_movements;
  v_wh    uuid := public.fn_warehouse_for('customer_fabric');
  v_line  jsonb;
  v_item  public.items;
  v_qty   numeric;
  v_unit  text;
  v_ids   uuid[] := '{}';
  v_prev  jsonb;
begin
  perform public.fn_require('inventory.receive');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  select to_jsonb(m) into v_prev
    from public.fabric_movements m
   where m.idempotency_key = p_key and p_key is not null
   limit 1;
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, request_hash, created_by)
  values
    ('receipt', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''), p_key, v_hash, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    /* Fabric arrives by colour, so a colour with no item means "the fabric this
       customer sends", tracked as one item per colour. */
    if nullif(v_line ->> 'item_id', '') is null
       and coalesce(btrim(v_line ->> 'name'), '') = ''
       and coalesce(btrim(v_line ->> 'color'), '') <> '' then
      v_line := v_line || jsonb_build_object('name', btrim(v_line ->> 'color'), 'unit', 'متر');
    end if;

    if nullif(v_line ->> 'item_id', '') is not null then
      select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
      if not found then
        perform public.fn_raise('E_NOT_FOUND', 'item not found');
      end if;
      v_unit := v_item.base_unit;
    else
      if coalesce(btrim(v_line ->> 'name'), '') = '' then
        perform public.fn_raise('E_REQUIRED', 'write the item name');
      end if;
      select * into v_item from public.items
       where lower(btrim(name)) = lower(btrim(v_line ->> 'name'))
       limit 1;
      if found then
        v_unit := v_item.base_unit;
      else
        v_unit := coalesce(nullif(btrim(coalesce(v_line ->> 'unit', '')), ''), 'قطعة');
        insert into public.items (code, name, category, base_unit, created_by)
        values (public.fn_next_code('ITM'), btrim(v_line ->> 'name'), 'fabric', v_unit, auth.uid())
        returning * into v_item;
      end if;
    end if;

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       ownership, customer_id, production_order_id, source_type, source_id,
       idempotency_key, created_by)
    values
      (p_date, 'receipt', 'in', v_item.id, v_wh, v_qty, v_unit,
       'customer', p_customer, p_order, 'customer_receipt', v_move.id,
       case when p_key is null then null else p_key || ':' || v_item.id end, auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters, production_order_id)
    values (v_move.id, v_item.id, v_qty, p_order);

    v_ids := array_append(v_ids, v_item.id);
  end loop;

  perform public.fn_audit('insert', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', jsonb_array_length(p_lines)));
  return jsonb_build_object('id', v_move.id, 'item_ids', to_jsonb(v_ids));
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_receive_customer_fabric(p_customer, p_date, p_lines, p_notes, p_key)
-- Fabric arrives in meters and is stored against the customer.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_receive_customer_fabric(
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
begin
  perform public.fn_require('production.fabric.receive');
  -- fabric receipts are the same ledger movement as supplies, different permission
  return public.rpc_receive_customer_supplies(p_customer, p_date, p_lines, null, p_notes, p_key);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_purchase_supplies(p_account, p_date, p_lines, p_shipping,
--                       p_shipping_description, p_order, p_supplier,
--                       p_notes, p_payment, p_key)
--
-- p_lines: [{ item_id?, name?, category?, unit?, quantity, unit_cost }]
-- Money leaves the account by the item total plus shipping; stock comes in.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_purchase_supplies(
  p_account              uuid,
  p_date                 date,
  p_lines                jsonb,
  p_shipping             numeric default 0,
  p_shipping_description text default null,
  p_order                uuid default null,
  p_supplier             text default null,
  p_notes                text default null,
  p_payment              jsonb default '{}'::jsonb,
  p_key                  text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash      text := public.fn_request_hash(jsonb_build_object(
                       'account', p_account, 'date', p_date, 'lines', p_lines,
                       'shipping', p_shipping, 'order', p_order));
  v_prev      jsonb;
  v_purchase  public.purchases;
  v_wh        uuid := public.fn_warehouse_for('factory_consumables');
  v_line      jsonb;
  v_item      public.items;
  v_qty       numeric;
  v_cost      numeric;
  v_unit      text;
  v_items     numeric := 0;
  v_total     numeric;
  v_method    text := nullif(p_payment ->> 'method', '');
begin
  perform public.fn_require('inventory.receive');

  if p_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the paying account');
  end if;
  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'pick a date');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;
  if coalesce(p_shipping, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'shipping cannot be negative');
  end if;
  if coalesce(p_shipping, 0) > 0
     and length(btrim(coalesce(p_shipping_description, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a description for the shipping cost');
  end if;

  v_prev := public.fn_replay('rpc_purchase_supplies', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  -- total the lines first so the header can be written in one go
  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty  := coalesce((v_line ->> 'quantity')::numeric, 0);
    v_cost := coalesce((v_line ->> 'unit_cost')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;
    if v_cost < 0 then
      perform public.fn_raise('E_INVALID', 'unit cost cannot be negative');
    end if;
    v_items := v_items + (v_qty * v_cost);
  end loop;

  v_items := public.fn_money(v_items);
  v_total := public.fn_money(v_items + coalesce(p_shipping, 0));
  if v_total <= 0 then
    perform public.fn_raise('E_INVALID', 'the purchase total must be greater than zero');
  end if;

  perform public.fn_assert_funds(p_account, -v_total);

  insert into public.purchases
    (code, purchase_date, supplier, account_id, items_total, shipping,
     shipping_description, production_order_id, notes, method_code, reference_no,
     cheque_due_date, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PUR'), p_date,
     nullif(btrim(coalesce(p_supplier, '')), ''),
     p_account, v_items, public.fn_money(coalesce(p_shipping, 0)),
     case when coalesce(p_shipping, 0) > 0 then btrim(p_shipping_description) end,
     p_order, nullif(btrim(coalesce(p_notes, '')), ''),
     v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p_payment ->> 'reference', '')), '') end,
     case when v_method = 'cheque' then nullif(p_payment ->> 'due_date', '')::date end,
     p_key, v_hash, auth.uid())
  returning * into v_purchase;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty  := (v_line ->> 'quantity')::numeric;
    v_cost := coalesce((v_line ->> 'unit_cost')::numeric, 0);

    if nullif(v_line ->> 'item_id', '') is not null then
      select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
      v_unit := v_item.base_unit;
    else
      select * into v_item from public.items
       where lower(btrim(name)) = lower(btrim(v_line ->> 'name')) limit 1;
      if not found then
        v_unit := coalesce(nullif(btrim(coalesce(v_line ->> 'unit', '')), ''), 'قطعة');
        insert into public.items (code, name, category, base_unit, default_cost, created_by)
        values (public.fn_next_code('ITM'), btrim(v_line ->> 'name'),
                coalesce(nullif(v_line ->> 'category', ''), 'other'), v_unit, v_cost, auth.uid())
        returning * into v_item;
      else
        v_unit := v_item.base_unit;
      end if;
    end if;

    insert into public.purchase_lines (purchase_id, item_id, quantity, unit, unit_cost)
    values (v_purchase.id, v_item.id, v_qty, v_unit, v_cost);

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, production_order_id, source_type, source_id, created_by)
    values
      (p_date, 'receipt', 'in', v_item.id, v_wh, v_qty, v_unit,
       v_cost, 'factory', p_order, 'purchase', v_purchase.id, auth.uid());

    update public.items set default_cost = v_cost where id = v_item.id and v_cost > 0;
  end loop;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     method_code, reference_no, cheque_due_date, source_type, source_id, created_by)
  values
    (p_account, p_date, 'out', v_total,
     'مشتريات مستلزمات ' || v_purchase.code,
     v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p_payment ->> 'reference', '')), '') end,
     case when v_method = 'cheque' then nullif(p_payment ->> 'due_date', '')::date end,
     'purchase', v_purchase.id, auth.uid());

  -- shipping is a cost in its own right when a description was given
  if coalesce(p_shipping, 0) > 0 then
    perform public.fn_audit('insert', 'purchases', v_purchase.id::text, null,
      jsonb_build_object('shipping', p_shipping,
                         'shipping_description', p_shipping_description));
  end if;

  perform public.fn_audit('insert', 'purchases', v_purchase.id::text, null, to_jsonb(v_purchase));
  perform public.fn_remember('rpc_purchase_supplies', p_key, v_hash, to_jsonb(v_purchase));
  return to_jsonb(v_purchase);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_void_purchase(p_id, p_reason, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_void_purchase(p_id uuid, p_reason text, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old  public.purchases;
  v_new  public.purchases;
  v_txn  public.financial_transactions;
  v_line public.purchase_lines;
begin
  perform public.fn_require('inventory.reverse');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.purchases where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'purchase not found');
  end if;
  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this purchase is already void');
  end if;

  update public.purchases set status = 'void', void_reason = btrim(p_reason)
   where id = p_id returning * into v_new;

  -- put the stock back out
  for v_line in select * from public.purchase_lines where purchase_id = p_id
  loop
    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, source_type, source_id, reverses_id, created_by)
    select current_date, 'return', 'out', v_line.item_id,
           public.fn_warehouse_for('factory_consumables'),
           v_line.quantity, v_line.unit, v_line.unit_cost, 'factory',
           'reversal', p_id, t.id, auth.uid()
      from public.inventory_transactions t
     where t.source_type = 'purchase' and t.source_id = p_id and t.item_id = v_line.item_id
     limit 1;
  end loop;

  select * into v_txn from public.financial_transactions
   where source_type = 'purchase' and source_id = p_id and reverses_id is null limit 1;
  if found then
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, reverses_id, created_by)
    values (v_txn.account_id, current_date, 'in', v_txn.amount,
            'إلغاء مشتريات: ' || coalesce(v_txn.description, ''),
            'reversal', v_txn.id, v_txn.id, auth.uid());
  end if;

  perform public.fn_audit('void', 'purchases', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_issue_supplies(p_order, p_date, p_lines, p_notes, p_key)
--
-- p_lines: [{ item_id, quantity, owner?: 'factory'|'customer' }]
-- Customer-owned stock can only be issued against that customer's order.
-- -----------------------------------------------------------------------------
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

  -- replay guard: look for a row written by this key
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

    if v_owner = 'customer' then
      if v_cust is null then
        perform public.fn_raise('E_INVALID', 'customer stock needs an order');
      end if;
      v_avail := public.fn_on_hand(v_item.id, 'customer', v_cust);
      v_wh := public.fn_warehouse_for('customer_fabric');
    else
      v_avail := public.fn_on_hand(v_item.id, 'factory', null);
      v_wh := public.fn_warehouse_for('factory_consumables');
    end if;

    -- account for repeats of the same item inside one request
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

-- -----------------------------------------------------------------------------
-- rpc_customer_supply_stock() — customer-owned balances, for the supplies page.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_customer_supply_stock()
returns table (
  customer_id uuid, customer text, item_id uuid, code text, name text,
  base_unit text, quantity numeric
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select t.customer_id, c.name, i.id, i.code, i.name, i.base_unit,
         sum(case when t.direction = 'in' then t.quantity else -t.quantity end)
  from public.inventory_transactions t
  join public.items i on i.id = t.item_id
  join public.customers c on c.id = t.customer_id
  where t.ownership = 'customer'
  group by t.customer_id, c.name, i.id, i.code, i.name, i.base_unit
  having sum(case when t.direction = 'in' then t.quantity else -t.quantity end) <> 0
  order by c.name, i.name;
$$;

-- -----------------------------------------------------------------------------
-- rpc_move_stock(p_item, p_from, p_to, p_quantity, p_date, p_notes, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_move_stock(
  p_item     uuid,
  p_from     uuid,
  p_to       uuid,
  p_quantity numeric,
  p_date     date,
  p_notes    text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_group uuid := gen_random_uuid();
  v_item  public.items;
begin
  perform public.fn_require('inventory.transfer');

  if coalesce(p_quantity, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
  end if;
  if p_from = p_to then
    perform public.fn_raise('E_INVALID', 'pick two different warehouses');
  end if;

  select * into v_item from public.items where id = p_item;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'item not found');
  end if;

  insert into public.inventory_transactions
    (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
     ownership, source_type, transfer_group_id, notes, created_by)
  values
    (coalesce(p_date, current_date), 'transfer', 'out', p_item, p_from, p_quantity,
     v_item.base_unit, 'factory', 'transfer', v_group,
     nullif(btrim(coalesce(p_notes, '')), ''), auth.uid());

  insert into public.inventory_transactions
    (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
     ownership, source_type, transfer_group_id, notes, created_by)
  values
    (coalesce(p_date, current_date), 'transfer', 'in', p_item, p_to, p_quantity,
     v_item.base_unit, 'factory', 'transfer', v_group,
     nullif(btrim(coalesce(p_notes, '')), ''), auth.uid());

  perform public.fn_audit('transfer', 'inventory_transactions', p_item::text, null,
                          jsonb_build_object('quantity', p_quantity, 'group', v_group));
  return jsonb_build_object('transfer_group_id', v_group);
end;
$$;
