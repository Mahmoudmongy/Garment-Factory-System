-- =============================================================================
-- Demo data for local use.
--
-- Everything here goes through the same RPCs the app calls, so the demo obeys
-- every rule the real screens do (permissions, stock checks, idempotency). If a
-- number looks wrong on a screen it is because the engine computed it, not
-- because a seed wrote a plausible-looking constant.
--
--   docker exec -i gfspg psql -U postgres -d gf3 -v ON_ERROR_STOP=1 -q \
--     < tools/seed_demo.sql
--
-- Runs as the seeded admin. Safe to re-run: it bails out if orders exist.
-- =============================================================================

set client_min_messages = warning;

do $$
declare
  v_admin   uuid;
  v_cust1   uuid;
  v_cust2   uuid;
  v_worker1 uuid;
  v_worker2 uuid;
  v_worker3 uuid;
  v_cash    uuid;
  v_item    uuid;
  v_order1  uuid;
  v_order2  uuid;
  v_tpl     uuid;
  v_bundle  uuid;
  v_assign  uuid;
  v_b2      uuid;
  v_a2      uuid;
  v_code    text;
  v_code2   text;
  v_day     date := current_date;
begin
  if exists (select 1 from public.production_orders) then
    raise notice 'demo data already present — nothing to do';
    return;
  end if;

  select id into v_admin from public.profiles order by created_at limit 1;
  if v_admin is null then
    raise exception 'no profile found — create the admin user before seeding';
  end if;
  perform set_config('request.jwt.claims',
                     json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);

  -- ---------------------------------------------------------------- accounts
  v_cash := (public.rpc_create_financial_account(
    jsonb_build_object('name', 'الخزنة', 'account_type', 'cash',
                       'opening_balance', 50000),
    'demo-acc-1') ->> 'id')::uuid;

  perform public.rpc_create_financial_account(
    jsonb_build_object('name', 'بنك مصر', 'account_type', 'bank',
                       'opening_balance', 120000),
    'demo-acc-2');

  -- ---------------------------------------------------------------- customers
  v_cust1 := (public.rpc_create_customer(
    jsonb_build_object('name', 'محمود الجندي', 'phone', '01011550189',
                       'op_letter', 'M'),
    'demo-cust-1') ->> 'id')::uuid;

  v_cust2 := (public.rpc_create_customer(
    jsonb_build_object('name', 'عبد الرحمن الجمل', 'phone', '01000000001',
                       'op_letter', 'A'),
    'demo-cust-2') ->> 'id')::uuid;

  -- ---------------------------------------------------------------- workers
  v_worker1 := (public.rpc_create_employee(
    jsonb_build_object('full_name', 'محمد محمود', 'job_title', 'تعريش',
                       'employment_type', 'piece_rate', 'phone', '01011550189',
                       'craft_stages', jsonb_build_array('collar', 'chest')),
    'demo-emp-1') ->> 'id')::uuid;

  v_worker2 := (public.rpc_create_employee(
    jsonb_build_object('full_name', 'سيد الخياط', 'job_title', 'خياط',
                       'employment_type', 'piece_rate', 'phone', '01000000002',
                       'craft_stages', jsonb_build_array('assembly')),
    'demo-emp-2') ->> 'id')::uuid;

  v_worker3 := (public.rpc_create_employee(
    jsonb_build_object('full_name', 'أحمد الكوى', 'job_title', 'كوى',
                       'employment_type', 'piece_rate',
                       'craft_stages', jsonb_build_array('press')),
    'demo-emp-3') ->> 'id')::uuid;

  -- ---------------------------------------------------------------- machine
  perform public.rpc_create_machine(
    jsonb_build_object('name', 'ماكينة أوفر 1', 'machine_type', 'overlock',
                       'code', 'OV-01'),
    'demo-mach-1');

  -- ---------------------------------------------------------------- supplies
  v_item := (public.rpc_create_item(
    jsonb_build_object('name', 'خيط أبيض', 'category', 'thread',
                       'base_unit', 'بكرة', 'min_quantity', 20),
    'demo-item-1') ->> 'id')::uuid;

  perform public.rpc_create_item(
    jsonb_build_object('name', 'أزرار', 'category', 'button',
                       'base_unit', 'قطعة', 'min_quantity', 100),
    'demo-item-2');

  -- stock in, paid from the cash box
  perform public.rpc_purchase_supplies(
    v_cash, v_day,
    jsonb_build_array(jsonb_build_object('item_id', v_item, 'quantity', 100,
                                         'unit_cost', 12)),
    0, null, null, 'مورد الخيوط', 'شراء خيط',
    jsonb_build_object('amount', 1200), 'demo-purch-1');

  -- ---------------------------------------------------------------- template
  v_tpl := (public.rpc_create_workflow_template('بنطلون', null, 'demo-tpl-1') ->> 'id')::uuid;
  perform public.rpc_set_template_stages(
    v_tpl,
    jsonb_build_array(
      jsonb_build_object('stage_code', 'collar', 'name_ar', 'التعريش', 'rate', 3,
                         'depends_on', jsonb_build_array()),
      jsonb_build_object('stage_code', 'assembly', 'name_ar', 'الخياطة', 'rate', 4,
                         'depends_on', jsonb_build_array('collar')),
      jsonb_build_object('stage_code', 'press', 'name_ar', 'الكوى', 'rate', 2,
                         'depends_on', jsonb_build_array('assembly'))),
    'demo-tpl-stages-1');

  -- ---------------------------------------------------------------- orders
  v_order1 := (public.rpc_create_production_order(
    jsonb_build_object(
      'customer_id', v_cust1, 'model', 'جاكيت تومي',
      'quantity', 240, 'unit_price', 130,
      'due_date', v_day + 14,
      'stages', jsonb_build_array(
        jsonb_build_object('stage_code', 'collar', 'name_ar', 'التعريش', 'rate', 3,
                           'depends_on', jsonb_build_array()),
        jsonb_build_object('stage_code', 'assembly', 'name_ar', 'الخياطة', 'rate', 4,
                           'depends_on', jsonb_build_array('collar')),
        jsonb_build_object('stage_code', 'press', 'name_ar', 'الكوى', 'rate', 2,
                           'depends_on', jsonb_build_array('assembly')))),
    'demo-order-1') ->> 'id')::uuid;

  v_order2 := (public.rpc_create_production_order(
    jsonb_build_object(
      'customer_id', v_cust2, 'model', 'قميص كلاسيك',
      'quantity', 120, 'unit_price', 95,
      'due_date', v_day + 21,
      'stages', jsonb_build_array(
        jsonb_build_object('stage_code', 'collar', 'name_ar', 'التعريش', 'rate', 3,
                           'depends_on', jsonb_build_array()),
        jsonb_build_object('stage_code', 'assembly', 'name_ar', 'الخياطة', 'rate', 4,
                           'depends_on', jsonb_build_array('collar')))),
    'demo-order-2') ->> 'id')::uuid;

  -- customer-supplied fabric against order 1, in the shape the warehouse
  -- screen sends: a colour and a metre count, no item id
  perform public.rpc_receive_customer_fabric(
    v_cust1, v_day,
    jsonb_build_array(
      jsonb_build_object('color', 'كحلي', 'meters', 300),
      jsonb_build_object('color', 'أسود', 'meters', 200)),
    'قماش العميل', 'demo-fabric-in-1');

  -- ---------------------------------------------------------------- cutting
  -- Bundle codes are generated (<customer letter><size><serial>), so the seed
  -- reads them back instead of assuming a shape.
  perform public.rpc_execute_cutting(
    v_order1,
    jsonb_build_array(
      jsonb_build_object('quantity', 120, 'color', 'كحلي', 'size', 'M'),
      jsonb_build_object('quantity', 120, 'color', 'أسود', 'size', 'L')),
    v_day, 'demo-cut-1');

  perform public.rpc_execute_cutting(
    v_order2,
    jsonb_build_array(jsonb_build_object('quantity', 120, 'size', 'M')),
    v_day, 'demo-cut-2');

  -- ---------------------------------------------------------------- work
  -- assign the first bundle at its first stage, then receive it
  select b.id, b.op_code into v_bundle, v_code from public.bundles b
   where b.order_id = v_order1 order by b.op_code limit 1;

  v_assign := (public.rpc_assign_bundle(v_code, 'collar', v_worker1,
                                        'demo-assign-1') ->> 'id')::uuid;
  perform public.rpc_receive_work(v_assign, 120, 0, 0, v_day,
                                  '[]'::jsonb, 'demo-recv-1');

  -- second stage for the same bundle
  v_a2 := (public.rpc_assign_bundle(v_code, 'assembly', v_worker2,
                                    'demo-assign-2') ->> 'id')::uuid;
  perform public.rpc_receive_work(v_a2, 118, 2, 0, v_day,
    jsonb_build_array(jsonb_build_object('reason', 'خياطة غير مستقيمة', 'quantity', 2)),
    'demo-recv-2');

  -- order 2 started at the first stage
  select b.id, b.op_code into v_b2, v_code2 from public.bundles b
   where b.order_id = v_order2 order by b.op_code limit 1;
  perform public.rpc_assign_bundle(v_code2, 'collar', v_worker1, 'demo-assign-3');

  -- ---------------------------------------------------------------- expenses
  perform public.rpc_record_expense(
    jsonb_build_object('category', (select id from public.expense_categories
                                     where code = 'CAT09'),
                       'account', v_cash, 'amount', 850, 'date', v_day,
                       'description', 'فاتورة كهرباء الورشة'),
    'demo-exp-1');

  raise notice 'demo data seeded: 2 customers, 3 workers, 2 orders, % bundle(s)',
               (select count(*) from public.bundles);
end;
$$;
