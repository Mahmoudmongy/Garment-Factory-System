-- ============================================================================
-- 0115 — سلامة الدورة المخزنية: تعدد المخازن، تكرار الإرسال، وربط العميل بالأمر.
--
-- العيوب المؤكدة التي يعالجها هذا الترحيل:
--  1) الصرف كان يقرأ من أول مخزن فقط بينما شاشة الرصيد تجمع كل المخازن، فنقل
--     المخزون لمخزن مصنع ثانٍ يجعله يظهر ولا يُصرف. الصرف/المرتجع الآن يوزّعان
--     الكمية على كل المخازن النشطة من النوع المطلوب.
--  2) إعادة إرسال شراء بنفس المفتاح بالتوازي كانت تُسجّل الشراء مرتين (حركة
--     مخزون ونقد مزدوجة). أُضيف قفل مفتاح الطلب قبل فحص التكرار، مع مفاتيح
--     idempotency لحركات المخزون.
--  3) خيارات مخازن في الواجهة (customer_supplies/returns) غير موجودة في قيد
--     قاعدة البيانات. صار الخادم يرفضها برسالة واضحة، وأُزيلت من الواجهة.
--  4) استلام مستلزمات عميل على أمر يخص عميلًا آخر كان يُقبل. صار مربوطًا.
--  5) سطران لنفس الصنف بملكيتين مختلفتين كانا يفشلان بسبب عدّاد مشترك. أُزيل.
--  6) v_customer_fabric كان يضاعف الرصيد عند تكرار استلام مرتبط بنفس الأمر.
--  7) v_supply_stock كان يعرض أعلى تكلفة بدل آخر تكلفة.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. إنشاء/تعديل المخزن: رفض الأنواع غير المدعومة برسالة واضحة.
-- ---------------------------------------------------------------------------
create or replace function public.rpc_create_warehouse(
  p_name text,
  p_kind text default 'factory_consumables',
  p_key  text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('name', p_name, 'kind', p_kind));
  v_prev jsonb;
  v_row  public.warehouses;
  v_kind text;
begin
  perform public.fn_require('inventory.warehouse.manage');

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_create_warehouse'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_create_warehouse', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p_name), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'warehouse name is required');
  end if;

  v_kind := coalesce(nullif(btrim(coalesce(p_kind, '')), ''), 'factory_consumables');
  if v_kind not in ('customer_fabric', 'factory_consumables', 'finished_goods') then
    perform public.fn_raise('E_INVALID', 'unsupported warehouse kind: ' || v_kind);
  end if;

  insert into public.warehouses (code, name, kind, created_by)
  values (public.fn_next_code('WH', 3), btrim(p_name), v_kind, auth.uid())
  returning * into v_row;

  perform public.fn_audit('insert', 'warehouses', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_warehouse', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

create or replace function public.rpc_update_warehouse(
  p_id   uuid,
  p_name text default null,
  p_kind text default null,
  p_key  text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id', p_id, 'name', p_name, 'kind', p_kind));
  v_prev jsonb;
  v_old  public.warehouses;
  v_new  public.warehouses;
  v_kind text;
begin
  perform public.fn_require('inventory.warehouse.manage');

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_update_warehouse'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_update_warehouse', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_old from public.warehouses where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'warehouse not found');
  end if;

  if p_name is not null and btrim(p_name) = '' then
    perform public.fn_raise('E_REQUIRED', 'warehouse name cannot be blank');
  end if;

  v_kind := coalesce(nullif(btrim(coalesce(p_kind, '')), ''), v_old.kind);
  if v_kind not in ('customer_fabric', 'factory_consumables', 'finished_goods') then
    perform public.fn_raise('E_INVALID', 'unsupported warehouse kind: ' || v_kind);
  end if;

  /* تغيير النوع بيحوّل مخزن كامل من ملكية لملكية تانية. لو ده آخر مخزن
     النوع القديم، الحركات الجاية مالهاش مكان تروحه. */
  if v_kind <> v_old.kind then
    /* تغيير نوع مخزن فيه حركات يغيّر ملكية/مسار المخزون الموجود فيه. */
    if exists (select 1 from public.inventory_transactions where warehouse_id = p_id) then
      perform public.fn_raise('E_INVALID',
        'warehouse has stock movements; create a new warehouse instead of changing its kind');
    end if;
    if (select count(*) from public.warehouses
          where kind = v_old.kind and is_active and id <> p_id) = 0 then
      perform public.fn_raise('E_INVALID',
        'ده آخر مخزن من نوعه — أنشئ مخزن بديل قبل ما تغيّر النوع');
    end if;
  end if;

  update public.warehouses set
    name = coalesce(nullif(btrim(coalesce(p_name, '')), ''), name),
    kind = v_kind
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'warehouses', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  perform public.fn_remember('rpc_update_warehouse', p_key, v_hash, to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. الشراء: قفل مفتاح الإرسال ومفاتيح مخزون لكل سطر.
-- ---------------------------------------------------------------------------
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
  p_key                  text default null,
  p_supplier_id          uuid default null,
  p_paid_now             numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash      text := public.fn_request_hash(jsonb_build_object(
                       'account', p_account, 'date', p_date, 'lines', p_lines,
                       'shipping', p_shipping, 'shipping_description', p_shipping_description,
                       'order', p_order, 'supplier', p_supplier, 'supplier_id', p_supplier_id,
                       'paid_now', p_paid_now, 'notes', p_notes, 'payment', p_payment));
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
  v_paid      numeric;
  v_sup       public.suppliers;
  v_line_no   integer := 0;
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

  /* نفس مفتاح الإرسال لازم يتسلسل قبل فحص التكرار، وإلا طلبان متوازيان
     يمرّان من الفحص ويُسجّلان الشراء مرتين. */
  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_purchase_supplies'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_purchase_supplies', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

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

  if p_supplier_id is not null then
    select * into v_sup from public.suppliers where id = p_supplier_id;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'supplier not found');
    end if;
    v_paid := public.fn_money(coalesce(p_paid_now, 0));
    if v_paid < 0 then
      perform public.fn_raise('E_INVALID', 'paid now cannot be negative');
    end if;
    if v_paid > v_total then
      perform public.fn_raise('E_INVALID', 'paid now cannot exceed the total');
    end if;
  else
    v_paid := v_total;
  end if;

  if v_paid > 0 then
    perform public.fn_assert_funds(p_account, -v_paid);
  end if;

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

  if p_supplier_id is not null then
    update public.purchases
       set supplier_id = p_supplier_id, paid_now = v_paid
     where id = v_purchase.id
     returning * into v_purchase;
  end if;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    v_qty  := (v_line ->> 'quantity')::numeric;
    v_cost := coalesce((v_line ->> 'unit_cost')::numeric, 0);

    if nullif(v_line ->> 'item_id', '') is not null then
      select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
      if not found then
        perform public.fn_raise('E_NOT_FOUND', 'item not found');
      end if;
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
       unit_cost, ownership, production_order_id, source_type, source_id,
       idempotency_key, created_by)
    values
      (p_date, 'receipt', 'in', v_item.id, v_wh, v_qty, v_unit,
       v_cost, 'factory', p_order, 'purchase', v_purchase.id,
       case when p_key is null or p_key = '' then null
            else p_key || ':line:' || v_line_no end,
       auth.uid());

    update public.items set default_cost = v_cost where id = v_item.id and v_cost > 0;
  end loop;

  if v_paid > 0 then
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       method_code, reference_no, cheque_due_date, source_type, source_id, created_by)
    values
      (p_account, p_date, 'out', v_paid,
       'مشتريات مستلزمات ' || v_purchase.code,
       v_method,
       case when v_method = 'cash' then null
            else nullif(btrim(coalesce(p_payment ->> 'reference', '')), '') end,
       case when v_method = 'cheque' then nullif(p_payment ->> 'due_date', '')::date end,
       'purchase', v_purchase.id, auth.uid());
  end if;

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

-- ---------------------------------------------------------------------------
-- 3. صرف المستلزمات: توزيع على كل مخازن النوع، ورفع تعارض عدّاد الملكية.
-- ---------------------------------------------------------------------------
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
  v_hash      text := public.fn_request_hash(jsonb_build_object(
                      'order', p_order, 'date', p_date, 'lines', p_lines,
                      'notes', p_notes));
  v_prev      jsonb;
  v_line      jsonb;
  v_item      public.items;
  v_qty       numeric;
  v_cost      numeric;
  v_owner     text;
  v_cust      uuid;
  v_avail     numeric;
  v_remaining numeric;
  v_take      numeric;
  v_kinds     text[];
  v_wh        uuid;
  v_wh_no     integer;
  v_count     integer := 0;
  v_line_no   integer := 0;
begin
  perform public.fn_require('inventory.issue');

  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'pick a date');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_issue_supplies'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_issue_supplies', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_order is not null then
    select customer_id into v_cust from public.production_orders where id = p_order;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'order not found');
    end if;
  end if;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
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
    if v_owner not in ('factory', 'customer') then
      perform public.fn_raise('E_INVALID', 'owner must be factory or customer');
    end if;
    if v_owner = 'customer' and v_cust is null then
      perform public.fn_raise('E_INVALID', 'customer stock needs an order');
    end if;

    perform public.fn_lock_stock(
      v_item.id, v_owner,
      case when v_owner = 'customer' then v_cust else null end);

    v_kinds := case when v_owner = 'customer'
                    then array['customer_fabric']
                    else array['factory_consumables', 'finished_goods'] end;

    select coalesce(
      (select i2.unit_cost
         from public.inventory_transactions i2
        where i2.item_id = v_item.id
          and i2.direction = 'in'
          and i2.ownership = 'factory'
          and i2.unit_cost is not null
          and not exists (select 1 from public.inventory_transactions r where r.reverses_id = i2.id)
          and i2.transaction_date <= p_date
        order by i2.transaction_date desc, i2.created_at desc, i2.seq desc
        limit 1),
      (select i2.unit_cost
         from public.inventory_transactions i2
        where i2.item_id = v_item.id
          and i2.direction = 'in'
          and i2.ownership = 'factory'
          and i2.unit_cost is not null
          and not exists (select 1 from public.inventory_transactions r where r.reverses_id = i2.id)
        order by i2.transaction_date desc, i2.created_at desc, i2.seq desc
        limit 1),
      v_item.default_cost, 0)
      into v_cost;

    v_remaining := v_qty;
    v_wh_no := 0;

    /* كل مخزن نشط من النوع المطلوب: نأخذ منه حتى تغطية الكمية. الرصيد يقرأ
       داخل نفس المعاملة، فالسطور السابقة من نفس الطلب مخصومة تلقائيًا. */
    for v_wh in
      select w.id
        from public.warehouses w
       where w.is_active and w.kind = any(v_kinds)
       order by w.created_at, w.id
    loop
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_item.id
         and t.warehouse_id = v_wh
         and t.ownership = v_owner
         and t.customer_id is not distinct from
             (case when v_owner = 'customer' then v_cust else null end);

      v_take := least(v_remaining, greatest(coalesce(v_avail, 0), 0));
      if v_take > 1e-9 then
        v_wh_no := v_wh_no + 1;
        insert into public.inventory_transactions
          (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
           unit_cost, ownership, customer_id, production_order_id, source_type, notes,
           idempotency_key, created_by)
        values
          (p_date, 'issue', 'out', v_item.id, v_wh, v_take, v_item.base_unit,
           v_cost, v_owner,
           case when v_owner = 'customer' then v_cust end,
           p_order, 'production', nullif(btrim(coalesce(p_notes, '')), ''),
           case when p_key is null or p_key = '' then null
                else p_key || ':l' || v_line_no || ':w' || v_wh_no end,
           auth.uid());
        v_remaining := v_remaining - v_take;
      end if;
      exit when v_remaining <= 1e-9;
    end loop;

    if v_remaining > 1e-9 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'requested quantity of ' || v_item.name || ' is more than the balance');
    end if;

    v_count := v_count + 1;
  end loop;

  perform public.fn_audit('insert', 'inventory_transactions', p_order::text, null,
                          jsonb_build_object('lines', v_count));
  perform public.fn_remember('rpc_issue_supplies', p_key, v_hash,
                             jsonb_build_object('lines', v_count));
  return jsonb_build_object('lines', v_count);
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. استلام قماش العميل: تكرار آمن ونتيجة موحّدة.
-- ---------------------------------------------------------------------------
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
                    'customer', p_customer, 'date', p_date, 'lines', p_lines));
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
  v_result jsonb;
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

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_receive_customer_fabric'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_receive_customer_fabric', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, request_hash, created_by)
  values
    ('receipt', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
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
      v_type := nullif(btrim(coalesce(v_line ->> 'fabric_type', '')), '');
      v_item := public.fn_fabric_item(
        coalesce(nullif(btrim(coalesce(v_line ->> 'color', '')), ''),
                 v_line ->> 'name'),
        v_type,
        coalesce(nullif(btrim(coalesce(v_line ->> 'unit', '')), ''), 'متر'));
      v_unit := v_item.base_unit;
    end if;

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
       case when p_key is null or p_key = '' then null else p_key || ':' || v_item.id end,
       auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters, color)
    values (v_move.id, v_item.id, v_qty, v_item.name);

    v_ids := array_append(v_ids, v_item.id);
  end loop;

  v_result := jsonb_build_object('id', v_move.id, 'item_ids', to_jsonb(v_ids));
  perform public.fn_audit('insert', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', jsonb_array_length(p_lines)));
  perform public.fn_remember('rpc_receive_customer_fabric', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. استلام مستلزمات العميل: ربط العميل بالأمر وتكرار آمن.
-- ---------------------------------------------------------------------------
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
  v_order_cust uuid;
  v_result jsonb;
  v_line_no integer := 0;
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

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_receive_customer_supplies'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_receive_customer_supplies', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_order is not null then
    select customer_id into v_order_cust
      from public.production_orders where id = p_order;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'order not found');
    end if;
    if v_order_cust <> p_customer then
      perform public.fn_raise('E_INVALID', 'the order belongs to another customer');
    end if;
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, request_hash, created_by)
  values
    ('receipt', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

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
       case when p_key is null or p_key = '' then null else p_key || ':l' || v_line_no end,
       auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters, production_order_id)
    values (v_move.id, v_item.id, v_qty, p_order);

    v_ids := array_append(v_ids, v_item.id);
  end loop;

  v_result := jsonb_build_object('id', v_move.id, 'item_ids', to_jsonb(v_ids));
  perform public.fn_audit('insert', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', jsonb_array_length(p_lines)));
  perform public.fn_remember('rpc_receive_customer_supplies', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. مرتجع قماش العميل: تكرار آمن وتوزيع على مخازن القماش النشطة.
-- ---------------------------------------------------------------------------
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
  v_hash      text := public.fn_request_hash(jsonb_build_object(
                      'customer', p_customer, 'date', p_date, 'lines', p_lines));
  v_prev      jsonb;
  v_move      public.fabric_movements;
  v_line      jsonb;
  v_item      public.items;
  v_qty       numeric;
  v_avail     numeric;
  v_remaining numeric;
  v_take      numeric;
  v_count     integer := 0;
  v_line_no   integer := 0;
  v_wh_no     integer;
  v_wh        uuid;
  v_item_id   uuid;
  v_type      text;
  v_result    jsonb;
begin
  perform public.fn_require('inventory.return');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_return_customer_fabric'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_return_customer_fabric', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, request_hash, created_by)
  values
    ('return', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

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

    select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;

    perform public.fn_lock_stock(v_item.id, 'customer', p_customer);

    v_remaining := v_qty;
    v_wh_no := 0;

    for v_wh in
      select w.id
        from public.warehouses w
       where w.is_active and w.kind = 'customer_fabric'
       order by w.created_at, w.id
    loop
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_item.id
         and t.warehouse_id = v_wh
         and t.ownership = 'customer'
         and t.customer_id = p_customer;

      v_take := least(v_remaining, greatest(coalesce(v_avail, 0), 0));
      if v_take > 1e-9 then
        v_wh_no := v_wh_no + 1;
        insert into public.inventory_transactions
          (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
           ownership, customer_id, source_type, source_id, idempotency_key, created_by)
        values
          (p_date, 'return', 'out', v_item.id, v_wh, v_take, v_item.base_unit,
           'customer', p_customer, 'customer_return', v_move.id,
           case when p_key is null or p_key = '' then null
                else p_key || ':l' || v_line_no || ':w' || v_wh_no end,
           auth.uid());
        v_remaining := v_remaining - v_take;
      end if;
      exit when v_remaining <= 1e-9;
    end loop;

    if v_remaining > 1e-9 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'the customer does not have that much ' || v_item.name);
    end if;

    insert into public.fabric_movement_lines (movement_id, item_id, meters, color)
    values (v_move.id, v_item.id, v_qty, v_item.name);

    v_count := v_count + 1;
  end loop;

  v_result := jsonb_build_object('id', v_move.id, 'lines', v_count);
  perform public.fn_audit('return', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', v_count));
  perform public.fn_remember('rpc_return_customer_fabric', p_key, v_hash, v_result);
  return v_result;
end;
$$;


-- ---------------------------------------------------------------------------
-- 9. الأصناف: قفل مفتاح الإرسال لمنع تكرار صنفين لنفس الطلب المتزامن.
-- ---------------------------------------------------------------------------
create or replace function public.rpc_create_item(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.items;
begin
  perform public.fn_require('inventory.item.manage');

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_create_item'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_create_item', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'item name is required');
  end if;

  insert into public.items (code, name, category, base_unit, default_cost, min_quantity, created_by)
  values (
    public.fn_next_code('ITM'),
    btrim(p ->> 'name'),
    coalesce(nullif(p ->> 'category', ''), 'other'),
    coalesce(nullif(btrim(coalesce(p ->> 'base_unit', '')), ''), 'قطعة'),
    nullif(p ->> 'default_cost', '')::numeric,
    nullif(p ->> 'min_quantity', '')::numeric,
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'items', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_item', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

create or replace function public.rpc_update_item(
  p_id uuid,
  p_name text default null,
  p_category text default null,
  p_unit text default null,
  p_min_quantity numeric default null,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
                   'id', p_id, 'name', p_name, 'category', p_category,
                   'unit', p_unit, 'min_quantity', p_min_quantity));
  v_prev jsonb;
  v_old  public.items;
  v_new  public.items;
begin
  perform public.fn_require('inventory.item.manage');

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_update_item'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_update_item', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_old from public.items where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'item not found');
  end if;

  if p_name is not null and btrim(p_name) = '' then
    perform public.fn_raise('E_REQUIRED', 'item name cannot be blank');
  end if;
  if p_min_quantity is not null and p_min_quantity < 0 then
    perform public.fn_raise('E_INVALID', 'minimum quantity cannot be negative');
  end if;

  update public.items set
    name         = coalesce(nullif(btrim(coalesce(p_name, '')), ''), name),
    category     = coalesce(nullif(btrim(coalesce(p_category, '')), ''), category),
    base_unit    = coalesce(nullif(btrim(coalesce(p_unit, '')), ''), base_unit),
    min_quantity = case when p_min_quantity is not null
                        then p_min_quantity else min_quantity end
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'items', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  perform public.fn_remember('rpc_update_item', p_key, v_hash, to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. إصلاح تقرير قماش العميل (كان يتضاعف مع تكرار السطور المرتبطة بأمر).
-- ---------------------------------------------------------------------------
create or replace view public.v_customer_fabric as
select t.customer_id,
       t.item_id,
       max(i.name) as color,
       sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as meters
  from public.inventory_transactions t
  join public.items i on i.id = t.item_id
 where t.ownership = 'customer'
 group by t.customer_id, t.item_id
having sum(case when t.direction = 'in' then t.quantity else -t.quantity end) <> 0;

-- ---------------------------------------------------------------------------
-- 8. آخر تكلفة شراء بدل أعلى تكلفة تاريخية.
-- ---------------------------------------------------------------------------
create or replace view public.v_supply_stock as
select i.id as item_id,
       i.code,
       i.name,
       i.category,
       i.base_unit,
       coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0) as quantity,
       coalesce(lc.unit_cost, 0) as last_cost,
       i.min_quantity,
       case when i.min_quantity is null then false
            else coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
                 <= i.min_quantity end as low
  from public.items i
  left join public.inventory_transactions t
         on t.item_id = i.id and t.ownership = 'factory'
  left join lateral (
    select t2.unit_cost
      from public.inventory_transactions t2
     where t2.item_id = i.id
       and t2.direction = 'in'
       and t2.ownership = 'factory'
       and t2.unit_cost is not null
       and not exists (select 1 from public.inventory_transactions r where r.reverses_id = t2.id)
     order by t2.transaction_date desc, t2.created_at desc, t2.seq desc
     limit 1
  ) lc on true
 where i.is_active and i.category <> 'fabric'
 group by i.id, i.code, i.name, i.category, i.base_unit, i.min_quantity, lc.unit_cost;

revoke all on function public.rpc_create_warehouse(text, text, text) from public, anon;
grant execute on function public.rpc_create_warehouse(text, text, text) to authenticated, service_role;
revoke all on function public.rpc_update_warehouse(uuid, text, text, text) from public, anon;
grant execute on function public.rpc_update_warehouse(uuid, text, text, text) to authenticated, service_role;
revoke all on function public.rpc_purchase_supplies(uuid, date, jsonb, numeric, text, uuid, text, text, jsonb, text, uuid, numeric) from public, anon;
grant execute on function public.rpc_purchase_supplies(uuid, date, jsonb, numeric, text, uuid, text, text, jsonb, text, uuid, numeric) to authenticated, service_role;
revoke all on function public.rpc_issue_supplies(uuid, date, jsonb, text, text) from public, anon;
grant execute on function public.rpc_issue_supplies(uuid, date, jsonb, text, text) to authenticated, service_role;
revoke all on function public.rpc_receive_customer_fabric(uuid, date, jsonb, text, text) from public, anon;
grant execute on function public.rpc_receive_customer_fabric(uuid, date, jsonb, text, text) to authenticated, service_role;
revoke all on function public.rpc_receive_customer_supplies(uuid, date, jsonb, uuid, text, text) from public, anon;
grant execute on function public.rpc_receive_customer_supplies(uuid, date, jsonb, uuid, text, text) to authenticated, service_role;
revoke all on function public.rpc_return_customer_fabric(uuid, date, jsonb, text, text) from public, anon;
grant execute on function public.rpc_return_customer_fabric(uuid, date, jsonb, text, text) to authenticated, service_role;

commit;
