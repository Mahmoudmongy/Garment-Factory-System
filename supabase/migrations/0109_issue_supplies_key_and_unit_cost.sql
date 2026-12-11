-- ============================================================================
-- 0109 — إصلاح مفتاح rpc_issue_supplies وختم تكلفة الوحدة على حركات الصرف.
--
-- خللان مرتبطان في نسخة 0069:
--
-- 1. عدم مطابقة المفتاح: الاستدعاء كان بيدوّر على
--    inventory_transactions.idempotency_key = p_key بالحرف، بينما الصفوف
--    بتتخزن بمفتاح p_key || ':' || رقم السطر. فالفحص عمره ما لقى حاجة،
--    وأي retry كانت بتصرف نفس الأسطر تاني وتخصم المخزون مرتين.
--    الإصلاح: fn_replay/fn_remember على rpc_idempotency زي باقي الـRPCs،
--    وبصمة الطلب بتشمل الـnotes كمان.
--
-- 2. تكلفة مواد الأمر بتطلع صفر: حركات الصرف كانت بتتدرج من غير
--    unit_cost، وfn_order_costs بيجمع quantity * unit_cost من
--    inventory_transactions، فكل صرف لأمر كان تكلفته صفر.
--    الإصلاح: ختم unit_cost على كل سطر صرف (آخر تكلفة شراء للصنف قبل
--    تاريخ الصرف، وإلا أحدث تكلفة شراء، وإلا items.default_cost)،
--    وbackfill للحركات القديمة اللي unit_cost فيها null بنفس المنطق.
-- ============================================================================
begin;

-- Backfill: stamp the missing unit cost on historical issue rows so order
-- material costs stop reading zero.
update public.inventory_transactions it
   set unit_cost = coalesce(
     (select i2.unit_cost
        from public.inventory_transactions i2
       where i2.item_id = it.item_id
         and i2.direction = 'in'
         and i2.unit_cost is not null
         and i2.transaction_date <= it.transaction_date
       order by i2.transaction_date desc, i2.created_at desc
       limit 1),
     (select i2.unit_cost
        from public.inventory_transactions i2
       where i2.item_id = it.item_id
         and i2.direction = 'in'
         and i2.unit_cost is not null
       order by i2.transaction_date desc, i2.created_at desc
       limit 1),
     (select i.default_cost
        from public.items i
       where i.id = it.item_id))
 where it.txn_type = 'issue'
   and it.direction = 'out'
   and it.unit_cost is null;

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
                      'order', p_order, 'date', p_date, 'lines', p_lines,
                      'notes', p_notes));
  v_prev    jsonb;
  v_line    jsonb;
  v_item    public.items;
  v_qty     numeric;
  v_cost    numeric;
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

  v_prev := public.fn_replay('rpc_issue_supplies', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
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

    /* ختم تكلفة الوحدة: آخر تكلفة شراء مسجلة للصنف قبل تاريخ الصرف،
       وإلا أحدث تكلفة شراء، وإلا التكلفة الافتراضية للصنف. من غيرها
       تكلفة مواد الأمر في fn_order_costs بتطلع صفر. */
    select coalesce(
      (select i2.unit_cost
         from public.inventory_transactions i2
        where i2.item_id = v_item.id
          and i2.direction = 'in'
          and i2.unit_cost is not null
          and i2.transaction_date <= p_date
        order by i2.transaction_date desc, i2.created_at desc
        limit 1),
      (select i2.unit_cost
         from public.inventory_transactions i2
        where i2.item_id = v_item.id
          and i2.direction = 'in'
          and i2.unit_cost is not null
        order by i2.transaction_date desc, i2.created_at desc
        limit 1),
      v_item.default_cost, 0)
      into v_cost;

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, customer_id, production_order_id, source_type, notes,
       idempotency_key, created_by)
    values
      (p_date, 'issue', 'out', v_item.id, v_wh, v_qty, v_item.base_unit,
       v_cost, v_owner,
       case when v_owner = 'customer' then v_cust end,
       p_order, 'production', nullif(btrim(coalesce(p_notes, '')), ''),
       case when p_key is null then null else p_key || ':' || v_count end, auth.uid());

    v_count := v_count + 1;
  end loop;

  perform public.fn_audit('insert', 'inventory_transactions', p_order::text, null,
                          jsonb_build_object('lines', v_count));
  perform public.fn_remember('rpc_issue_supplies', p_key, v_hash,
                             jsonb_build_object('lines', v_count));
  return jsonb_build_object('lines', v_count);
end;
$$;

revoke all on function public.rpc_issue_supplies(uuid, date, jsonb, text, text) from public, anon;
grant execute on function public.rpc_issue_supplies(uuid, date, jsonb, text, text) to authenticated, service_role;

commit;
