-- Fabric receipt and return match on colour *and* type.
--
-- 0034 gave items a fabric_type. These two RPCs are what turn a typed line
-- into an item, and both previously looked an item up by colour alone. Left
-- as-is, receiving "كحلي / قطن" and then "كحلي / بوليستر" would resolve to the
-- same item and merge two balances the screen shows as separate rows.
--
-- A line may now carry 'fabric_type'. When it does, the lookup and the created
-- item include it; when it does not, both fall back to the colour-only
-- behaviour these RPCs had before, so existing callers keep working.
--
-- Creating a type is part of receiving, not a separate step: the owner asked
-- for a type field that can be filled with something new from the receipt
-- itself. An unknown type therefore creates its item inline, exactly as an
-- unknown item name already does on the supplies receipt.

-- -----------------------------------------------------------------------------
-- fn_fabric_item(p_name, p_type, p_unit)
--
-- Resolve a colour/type pair to an item, creating it when absent. Both receipt
-- and return need the same rule, and duplicating it is how the two drift.
-- -----------------------------------------------------------------------------
create or replace function public.fn_fabric_item(
  p_name text,
  p_type text,
  p_unit text default 'متر'
)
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

  -- Match on the pair when a type was given, on the colour alone when not.
  -- Nulls never compare equal in SQL, so the type check has to be explicit.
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

revoke all on function public.fn_fabric_item(text, text, text) from anon;
grant execute on function public.fn_fabric_item(text, text, text) to authenticated;

-- -----------------------------------------------------------------------------
-- rpc_receive_customer_fabric: one row per colour/type line.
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
declare
  v_hash  text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'date', p_date,
                    'lines', p_lines));
  v_move  public.fabric_movements;
  v_wh    uuid := public.fn_warehouse_for('customer_fabric');
  v_line  jsonb;
  v_item  public.items;
  v_qty   numeric;
  v_unit  text;
  v_type  text;
  v_ids   uuid[] := '{}';
  v_prev  jsonb;
  v_seen  jsonb := '{}'::jsonb;
begin
  perform public.fn_require('production.fabric.receive');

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

    if nullif(v_line ->> 'item_id', '') is not null then
      select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
      if not found then
        perform public.fn_raise('E_NOT_FOUND', 'item not found');
      end if;
      v_unit := v_item.base_unit;
    else
      -- A colour with no item means "the fabric this customer sends". The type,
      -- when given, is part of what identifies it, and an unseen type is created.
      v_type := nullif(btrim(coalesce(v_line ->> 'fabric_type', '')), '');
      v_item := public.fn_fabric_item(
        coalesce(nullif(btrim(coalesce(v_line ->> 'color', '')), ''),
                 v_line ->> 'name'),
        v_type,
        coalesce(nullif(btrim(coalesce(v_line ->> 'unit', '')), ''), 'متر'));
      v_unit := v_item.base_unit;
    end if;

    -- Two lines of the same colour and type in one receipt would post two
    -- movements and make the receipt read as if one of them was lost. Adding
    -- the metres together is what the person entering them meant.
    if v_seen ? v_item.id::text then
      update public.fabric_movement_lines
         set meters = meters + v_qty
       where movement_id = v_move.id and item_id = v_item.id;
      update public.inventory_transactions
         set quantity = quantity + v_qty
       where source_id = v_move.id and item_id = v_item.id
         and ownership = 'customer';
      continue;
    end if;
    v_seen := v_seen || jsonb_build_object(v_item.id::text, true);

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       ownership, customer_id, production_order_id, source_type, source_id,
       idempotency_key, created_by)
    values
      (p_date, 'receipt', 'in', v_item.id, v_wh, v_qty, v_unit,
       'customer', p_customer, null, 'customer_receipt', v_move.id,
       case when p_key is null then null else p_key || ':' || v_item.id end, auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters, color)
    values (v_move.id, v_item.id, v_qty, v_item.name);

    v_ids := array_append(v_ids, v_item.id);
  end loop;

  perform public.fn_audit('insert', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', jsonb_array_length(p_lines)));
  return jsonb_build_object('id', v_move.id, 'item_ids', to_jsonb(v_ids));
end;
$$;

revoke all on function public.rpc_receive_customer_fabric(uuid, date, jsonb, text, text) from anon;
grant execute on function public.rpc_receive_customer_fabric(uuid, date, jsonb, text, text) to authenticated;

-- -----------------------------------------------------------------------------
-- rpc_return_customer_fabric: same matching, but the item must already exist —
-- a return of fabric the customer never sent is a mistake, not a new item.
-- -----------------------------------------------------------------------------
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

    v_avail := public.fn_on_hand(v_item.id, 'customer', p_customer)
               - coalesce((v_used ->> v_item.id::text)::numeric, 0);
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

revoke all on function public.rpc_return_customer_fabric(uuid, date, jsonb, text, text) from anon;
grant execute on function public.rpc_return_customer_fabric(uuid, date, jsonb, text, text) to authenticated;
