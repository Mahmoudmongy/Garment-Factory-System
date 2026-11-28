/* ============================================================================
   0093 — الأزرار الميتة الستة بقت دوال حقيقية.

   الشاشات كانت بتنادي ست دوال مش موجودة، وdb.js كان بيوقفها برسالة عربية
   بدل ما النداء يروح 404. الصلاحيات كانت موجودة في القاعدة من الأول
   (production.order.edit / inventory.item.manage / inventory.warehouse.manage /
   machine.maintenance) — يعني الميزة كانت متصمّمة واتنسى تنفيذها.

   القرارات اللي في الهجرة دي، وسببها:

   • rpc_update_order بيسمح بتقليل الكمية تحت المتقص. ده مقصود: تصحيح أمر
     قص غلط واقع حقيقي، والشاشة نفسها بتقول للمستخدم كده. الحارس الوحيد
     المنطقي هو التسليم: ما ينفعش الكمية تبقى أقل من اللي اتسلّم فعلًا،
     لأن ده مستند خرج للعميل ومش بيتلغي بتعديل رأس الأمر.

   • rpc_update_order_stages بيعدّل سعر وميعاد مرحلة على حدة. المرحلة اللي
     اتصرف عنها فلوس بالغلط مش بتتعدل — سعرها بقى في مستند صرف، وتعديله
     هيخلّي الصرف والتكلفة ما يتطابقوش. التصحيح هناك بيبقى بقيد تصحيحي، مش
     بتعديل السعر من تحت المستند.

   • rpc_update_item / rpc_update_warehouse بيتعدّلوا الاسم والتصنيف والنوع،
     والكود ثابت. الكود بيطبع على المستندات وبيتحفظ في تقارير قديمة.

   • rpc_log_maintenance بيسجّل الصيانة ويصرف تكلفتها من حساب حقيقي. لو
     التكلفة اتسجلت رقم معلّق، تقرير المصروفات هينقص بنفس القيمة، والتكلفة
     هتظهر مرة في كارت الماكينة ومرة مش موجودة في الحسابات.
   ========================================================================== */

begin;

-- -----------------------------------------------------------------------------
-- rpc_update_order — تعديل رأس أمر تشغيل قائم.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_order(
  p_id uuid,
  p_quantity integer default null,
  p_piece_price numeric default null,
  p_model text default null,
  p_order_date date default null,
  p_due_date date default null,
  p_notes text default null,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash      text := public.fn_request_hash(jsonb_build_object(
                   'id', p_id, 'quantity', p_quantity, 'piece_price', p_piece_price,
                   'model', p_model, 'order_date', p_order_date,
                   'due_date', p_due_date, 'notes', p_notes));
  v_prev      jsonb;
  v_old       public.production_orders;
  v_new       public.production_orders;
  v_delivered integer;
  v_qty       integer;
begin
  perform public.fn_require('production.order.edit');

  v_prev := public.fn_replay('rpc_update_order', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_old from public.production_orders where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_old.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'only open orders can be edited');
  end if;

  if p_quantity is not null and p_quantity <= 0 then
    perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
  end if;
  if p_piece_price is not null and p_piece_price < 0 then
    perform public.fn_raise('E_INVALID', 'unit price cannot be negative');
  end if;

  if p_quantity is not null and p_quantity <> v_old.quantity then
    select coalesce(sum(d.quantity), 0) into v_delivered
      from public.deliveries d
     where d.order_id = p_id;
    if p_quantity < v_delivered then
      perform public.fn_raise('E_INVALID',
        format('الكمية الجديدة (%s) أقل من اللي اتسلّم فعلًا (%s)', p_quantity, v_delivered));
    end if;
  end if;

  if p_model is not null and btrim(p_model) = '' then
    perform public.fn_raise('E_REQUIRED', 'model cannot be blank');
  end if;

  v_qty := coalesce(p_quantity, v_old.quantity);

  update public.production_orders set
    quantity   = v_qty,
    unit_price = coalesce(public.fn_money(p_piece_price), unit_price),
    model      = coalesce(nullif(btrim(coalesce(p_model, '')), ''), model),
    order_date = coalesce(p_order_date, order_date),
    due_date   = case when p_due_date is not null then p_due_date else due_date end,
    notes      = case when p_notes is not null
                      then nullif(btrim(p_notes), '') else notes end,
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'production_orders', p_id::text,
    to_jsonb(v_old), to_jsonb(v_new));
  perform public.fn_remember('rpc_update_order', p_key, v_hash, to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_order_stages — تعديل سعر/ميعاد مراحل أمر قائم.
--   p_stages: [{ stage_code, rate, due_date }]
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_order_stages(
  p_order uuid,
  p_stages jsonb,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object('order', p_order, 'stages', p_stages));
  v_prev    jsonb;
  v_order   public.production_orders;
  v_stage   jsonb;
  v_code    text;
  v_rate    numeric;
  v_paid    numeric;
  v_count   integer := 0;
begin
  perform public.fn_require('production.order.edit');

  v_prev := public.fn_replay('rpc_update_order_stages', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_order from public.production_orders where id = p_order;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_order.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'only open orders can be edited');
  end if;

  for v_stage in select * from jsonb_array_elements(coalesce(p_stages, '[]'::jsonb))
  loop
    v_code := v_stage ->> 'stage_code';
    if nullif(v_code, '') is null then
      perform public.fn_raise('E_REQUIRED', 'stage_code is required on every line');
    end if;
    if not exists (select 1 from public.production_order_stages
                    where order_id = p_order and stage_code = v_code) then
      perform public.fn_raise('E_NOT_FOUND', format('the order has no stage called %s', v_code));
    end if;

    v_rate := (v_stage ->> 'rate')::numeric;

    /* سعر اتقبض عليه شغل ما يتعدلش من هنا — الصرف اتعمل على الرقم القديم.
       work_receipts بتتعمل عند الاعتماد بس، فوجود صف فيها يعني فلوس اتصرفت. */
    if v_rate is not null then
      select coalesce(sum(wr.accepted * wa.rate), 0) into v_paid
        from public.work_receipts wr
        join public.work_assignments wa on wa.id = wr.assignment_id
        join public.bundles b on b.id = wa.bundle_id
       where b.order_id = p_order and wa.stage_code = v_code;
      if v_paid > 0 and v_rate <> (
           select rate from public.production_order_stages
            where order_id = p_order and stage_code = v_code) then
        perform public.fn_raise('E_INVALID',
          format('سعر المرحلة %s اتقبض عليه شغل — التصحيح بقيد، مش بتعديل السعر', v_code));
      end if;
    end if;

    update public.production_order_stages set
      rate     = coalesce(public.fn_money(v_rate), rate),
      due_date = case when v_stage ? 'due_date'
                      then nullif(v_stage ->> 'due_date', '')::date
                      else due_date end
    where order_id = p_order and stage_code = v_code;

    v_count := v_count + 1;
  end loop;

  perform public.fn_audit('update', 'production_order_stages', p_order::text,
    null, jsonb_build_object('updated_stages', v_count));

  v_prev := jsonb_build_object('order_id', p_order, 'updated', v_count);
  perform public.fn_remember('rpc_update_order_stages', p_key, v_hash, v_prev);
  return v_prev;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_item — تعديل بيانات صنف. الكود ثابت.
-- -----------------------------------------------------------------------------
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

-- -----------------------------------------------------------------------------
-- rpc_create_warehouse — مخزن جديد بكود تلقائي.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_warehouse(
  p_name text,
  p_kind text default 'factory_consumables',
  p_key text default null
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
begin
  perform public.fn_require('inventory.warehouse.manage');

  v_prev := public.fn_replay('rpc_create_warehouse', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p_name), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'warehouse name is required');
  end if;

  insert into public.warehouses (code, name, kind, created_by)
  values (
    public.fn_next_code('WH', 3),
    btrim(p_name),
    coalesce(nullif(btrim(coalesce(p_kind, '')), ''), 'factory_consumables'),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'warehouses', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_warehouse', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_warehouse — تعديل اسم/نوع مخزن. الكود ثابت.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_warehouse(
  p_id uuid,
  p_name text default null,
  p_kind text default null,
  p_key text default null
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

  /* تغيير النوع بيحوّل مخزن كامل من ملكية لملكية تانية. لو ده آخر مخزن
     النوع القديم، الحركات الجاية مالهاش مكان تروحه. */
  if v_kind <> v_old.kind then
    if exists (select 1 from public.inventory_transactions where warehouse_id = p_id)
       and (select count(*) from public.warehouses
             where kind = v_old.kind and is_active and id <> p_id) = 0 then
      perform public.fn_raise('E_INVALID',
        'ده آخر مخزن من نوعه وفيه حركات — أنشئ مخزن بديل قبل ما تغيّر النوع');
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

-- -----------------------------------------------------------------------------
-- rpc_log_maintenance — تسجيل صيانة ماكينة، وتكلفتها بتتحول مصروف حقيقي.
--
--   التكلفة بتروح صف في public.expenses بتصنيف «صيانة» (CAT12) ومربوط
--   بالماكينة في expenses.machine_id. الجدول ده موجود من 0010 وفيه العمود
--   machine_id من الأول، يعني التصميم كان بيقول كده من البداية.
--
--   ليه مش حركة مالية مباشرة: تقرير المصروفات بيقرا من expenses، فلو الصرف
--   اتسجل في financial_transactions بس، التكلفة هتظهر على كارت الماكينة
--   ومش هتظهر في تقرير المصروفات — رقمين لنفس الفلوس.
--
--   ليه الدالة بتكتب المصروف بنفسها مش بتنادي rpc_record_expense: الصلاحية
--   اللي بتحكم هنا machine.maintenance، واللي معاه الصلاحية دي (مدير المصنع
--   ومدير الإنتاج) مش معاه expense.create. النداء المتداخل كان هيترفض على
--   المستخدم الصح. الكود هنا بيكتب نفس الصفوف اللي rpc_record_expense
--   بيكتبها، بنفس التحقق، وبيتحاسب على صلاحية الصيانة.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_log_maintenance(
  p_machine uuid,
  p_description text,
  p_cost numeric default 0,
  p_date date default null,
  p_part text default null,
  p_account uuid default null,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                   'machine', p_machine, 'description', p_description,
                   'cost', p_cost, 'date', p_date, 'part', p_part,
                   'account', p_account));
  v_prev    jsonb;
  v_cost    numeric := public.fn_money(coalesce(p_cost, 0));
  v_date    date := coalesce(p_date, current_date);
  v_desc    text := btrim(coalesce(p_description, ''));
  v_machine public.machines;
  v_row     public.machine_maintenance;
  v_cat     uuid;
  v_expense public.expenses;
  v_txn     public.financial_transactions;
begin
  perform public.fn_require('machine.maintenance');

  v_prev := public.fn_replay('rpc_log_maintenance', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_machine from public.machines where id = p_machine;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'machine not found');
  end if;

  if length(v_desc) < 3 then
    perform public.fn_raise('E_REQUIRED', 'اكتب بيان الصيانة — ٣ حروف على الأقل');
  end if;
  if v_cost < 0 then
    perform public.fn_raise('E_INVALID', 'التكلفة ما تكونش بالسالب');
  end if;
  if v_cost > 0 and p_account is null then
    perform public.fn_raise('E_REQUIRED',
      'فيه تكلفة — اختار الحساب اللي هيدفع، عشان المصروف يتحسب مرة واحدة');
  end if;

  if v_cost > 0 then
    perform public.fn_assert_funds(p_account, -v_cost);

    select id into v_cat from public.expense_categories
     where code = 'CAT12' and is_active;
    if v_cat is null then
      perform public.fn_raise('E_MISSING', 'تصنيف مصروفات «صيانة» مش موجود — راجع إعدادات التصنيفات');
    end if;
  end if;

  insert into public.machine_maintenance
    (machine_id, maintenance_date, cost, description, part, account_id, created_by)
  values (p_machine, v_date, v_cost, v_desc, nullif(btrim(coalesce(p_part, '')), ''),
          p_account, auth.uid())
  returning * into v_row;

  if v_cost > 0 then
    insert into public.expenses
      (code, category_id, account_id, amount, expense_date, description,
       machine_id, idempotency_key, request_hash, created_by)
    values
      (public.fn_next_code('EXP'), v_cat, p_account, v_cost, v_date,
       format('صيانة %s — %s', v_machine.code, v_desc),
       p_machine, p_key, v_hash, auth.uid())
    returning * into v_expense;

    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, created_by)
    values (p_account, v_date, 'out', v_cost,
            format('صيانة %s — %s', v_machine.code, v_desc),
            'expense', v_expense.id, auth.uid())
    returning * into v_txn;
  end if;

  perform public.fn_audit('insert', 'machine_maintenance', v_row.id::text,
    null, jsonb_build_object(
      'maintenance', to_jsonb(v_row),
      'expense_id',  v_expense.id));

  v_prev := to_jsonb(v_row) || jsonb_build_object(
    'expense_id', v_expense.id,
    'tz',         v_txn.id);
  perform public.fn_remember('rpc_log_maintenance', p_key, v_hash, v_prev);
  return v_prev;
end;
$$;

-- -----------------------------------------------------------------------------
-- عمود قطعة الغيار: الشاشة بتسأل عليه، والجدول كان بيحفظه في الوصف.
-- -----------------------------------------------------------------------------
alter table public.machine_maintenance
  add column if not exists part text;

create or replace view public.v_ui_machine_maintenance as
  select
    m.id,
    m.machine_id,
    m.maintenance_date,
    m.maintenance_date   as done_on,
    m.cost,
    m.description,
    m.part,
    m.account_id,
    m.created_at
  from public.machine_maintenance m;

alter view public.v_ui_machine_maintenance set (security_invoker = true);
grant select on public.v_ui_machine_maintenance to authenticated, anon;

grant execute on function public.rpc_update_order(uuid, integer, numeric, text, date, date, text, text) to authenticated;
grant execute on function public.rpc_update_order_stages(uuid, jsonb, text) to authenticated;
grant execute on function public.rpc_update_item(uuid, text, text, text, numeric, text) to authenticated;
grant execute on function public.rpc_create_warehouse(text, text, text) to authenticated;
grant execute on function public.rpc_update_warehouse(uuid, text, text, text) to authenticated;
grant execute on function public.rpc_log_maintenance(uuid, text, numeric, date, text, uuid, text) to authenticated;

/* A new function carries EXECUTE for PUBLIC, and PUBLIC includes anon, so a
   fresh RPC is reachable by an unauthenticated caller until someone remembers
   to revoke it. 0015 revoked for the functions that existed then; anything
   created afterwards was exposed, which 020 caught. Revoke here and make the
   default safe so the next RPC cannot repeat it. */
revoke all on function public.rpc_update_order(uuid, integer, numeric, text, date, date, text, text) from public, anon;
revoke all on function public.rpc_update_order_stages(uuid, jsonb, text) from public, anon;
revoke all on function public.rpc_update_item(uuid, text, text, text, numeric, text) from public, anon;
revoke all on function public.rpc_create_warehouse(text, text, text) from public, anon;
revoke all on function public.rpc_update_warehouse(uuid, text, text, text) from public, anon;
revoke all on function public.rpc_log_maintenance(uuid, text, numeric, date, text, uuid, text) from public, anon;

/* service_role is the trusted backend identity and must keep reaching every
   function; revoking from PUBLIC would otherwise strip it too. */
grant execute on function public.rpc_update_order(uuid, integer, numeric, text, date, date, text, text) to service_role;
grant execute on function public.rpc_update_order_stages(uuid, jsonb, text) to service_role;
grant execute on function public.rpc_update_item(uuid, text, text, text, numeric, text) to service_role;
grant execute on function public.rpc_create_warehouse(text, text, text) to service_role;
grant execute on function public.rpc_update_warehouse(uuid, text, text, text) to service_role;
grant execute on function public.rpc_log_maintenance(uuid, text, numeric, date, text, uuid, text) to service_role;

alter default privileges in schema public revoke execute on functions from public;

commit;
