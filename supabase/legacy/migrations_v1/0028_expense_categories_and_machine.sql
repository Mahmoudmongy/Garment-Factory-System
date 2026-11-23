-- ============================================================================
-- 0028 — بنود المصروفات بقت بيانات مش كود، والمصروف يقدر يتسجّل على ماكينة.
--
-- البنود قبل كده كانت قائمة ثابتة في الواجهة (EXPENSE_CATS)، فإضافة بند
-- كانت محتاجة تعديل كود. دلوقتي ليها جدول و RPC، زي أي بيانات أساسية تانية.
-- كمان expenses.machine_id بيخلّي صيانة الماكينة تتسجل كمصروف مربوط بيها.
-- ============================================================================

-- ---------------------------------------------------------------- categories
create table if not exists public.expense_categories (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name_ar    text not null,
  is_active  boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists expense_categories_name_key
  on public.expense_categories (lower(name_ar));

-- البنود اللي كانت مكتوبة في الواجهة بتتزرع مرة واحدة عشان الشاشة
-- تفضل زي ما هي لأي شركة اتعملت عندها الهجرة.
insert into public.expense_categories (code, name_ar) values
  ('CAT01', 'كهربا'),
  ('CAT02', 'مياه'),
  ('CAT03', 'إيجار'),
  ('CAT04', 'صيانة'),
  ('CAT05', 'نقل وشحن'),
  ('CAT06', 'مرتبات إدارية'),
  ('CAT07', 'بوفيه ونظافة'),
  ('CAT08', 'أخرى')
on conflict (code) do nothing;

-- الرقم اللي بعد آخر بند مزروع، عشان الأكواد الجديدة ماتصادمش.
insert into public.code_counters (prefix, last_value)
values ('CAT', (select count(*) from public.expense_categories))
on conflict (prefix) do update
  set last_value = greatest(public.code_counters.last_value, excluded.last_value);

-- ---------------------------------------------------------------- machine link
alter table public.expenses
  add column if not exists machine_id uuid references public.machines(id);
create index if not exists expenses_machine_idx on public.expenses (machine_id);

-- ---------------------------------------------------------------- create category
create or replace function public.rpc_create_expense_category(p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text;
begin
  perform public.fn_require_permission('expense.create');
  if coalesce(trim(p_name), '') = '' then perform public.fn_raise('E_NAME_REQUIRED'); end if;

  if exists (select 1 from public.expense_categories
              where lower(name_ar) = lower(trim(p_name))) then
    perform public.fn_raise('E_DUPLICATE', trim(p_name));
  end if;

  v_code := public.fn_next_code('CAT', 2);
  insert into public.expense_categories (code, name_ar)
  values (v_code, trim(p_name))
  returning id into v_id;

  return jsonb_build_object('id', v_id, 'code', v_code, 'name_ar', trim(p_name));
end $$;

-- ---------------------------------------------------------------- create expense
-- نفس التوقيع القديم + p_machine في الآخر، فالاستدعاءات القديمة تفضل شغالة.
drop function if exists public.rpc_create_expense(uuid, text, text, numeric, date, uuid, text);

create or replace function public.rpc_create_expense(
  p_account uuid, p_category text, p_description text, p_amount numeric,
  p_date date default null, p_order uuid default null, p_key text default null,
  p_machine uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform public.fn_require_permission('expense.create');
  if p_amount is null or p_amount <= 0 then perform public.fn_raise('E_AMOUNT_POSITIVE'); end if;
  if coalesce(trim(p_description), '') = '' then perform public.fn_raise('E_DESCRIPTION_REQUIRED'); end if;

  if p_key is not null then
    select id into v_id from public.expenses where idempotency_key = p_key;
    if v_id is not null then return jsonb_build_object('id', v_id, 'replayed', true); end if;
  end if;

  insert into public.expenses
    (account_id, category, description, amount, expense_date, production_order_id,
     machine_id, idempotency_key)
  values (p_account, p_category, trim(p_description), p_amount,
          coalesce(p_date, public.fn_today()), p_order, p_machine, p_key)
  returning id into v_id;

  -- الفلوس بتخرج من الدرج في نفس اللحظة؛ مستند واحد، دفترين.
  insert into public.financial_transactions
    (account_id, amount, category, description, txn_date, production_order_id, idempotency_key)
  values (p_account, -p_amount, 'expense', trim(p_description),
          coalesce(p_date, public.fn_today()), p_order,
          case when p_key is null then null else p_key || ':cash' end);

  return jsonb_build_object('id', v_id, 'replayed', false);
end $$;

-- ---------------------------------------------------------------- multi-line receipt
-- المرجع بيستقبل أكتر من صنف في نفس المستند، وكل سطر ليه وحدته. النسخة
-- القديمة كانت بتاخد صنف واحد، فالسطور اللي بعد الأولى كانت بتضيع.
create or replace function public.rpc_receive_customer_supplies_multi(
  p_customer uuid, p_lines jsonb, p_date date default null,
  p_notes text default null, p_key text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_line jsonb;
  v_ids jsonb := '[]'::jsonb;
  v_res jsonb;
  v_item uuid;
  v_wh uuid;
  v_qty numeric;
  v_unit text;
begin
  perform public.fn_require_permission('inventory.receive');
  if p_customer is null then perform public.fn_raise('E_CUSTOMER_REQUIRED'); end if;
  if p_lines is null or jsonb_array_length(p_lines) = 0 then
    perform public.fn_raise('E_LINES_REQUIRED');
  end if;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_item := (v_line ->> 'item_id')::uuid;
    v_wh   := (v_line ->> 'warehouse_id')::uuid;
    v_qty  := (v_line ->> 'quantity')::numeric;
    v_unit := nullif(trim(coalesce(v_line ->> 'unit', '')), '');

    if v_item is null or v_wh is null then perform public.fn_raise('E_LINES_REQUIRED'); end if;
    if v_qty is null or v_qty <= 0 then perform public.fn_raise('E_QTY_POSITIVE'); end if;

    -- الوحدة بتتسجل على حركة المخزون، والصنف بياخد آخر وحدة اتسجل بيها
    -- عشان الفورم يفتح بيها المرة الجاية.
    v_res := public.rpc_move_stock(
      v_item, v_wh, v_qty, 'customer_receipt', 'customer', p_customer, null, 0,
      case when v_unit is null then p_notes else concat_ws(' · ', p_notes, 'وحدة: ' || v_unit) end,
      case when p_key is null then null else p_key || ':' || (v_line ->> 'item_id') end);

    if v_unit is not null then
      update public.items set base_unit = v_unit where id = v_item;
    end if;

    v_ids := v_ids || jsonb_build_array(v_res -> 'id');
  end loop;

  return jsonb_build_object('ids', v_ids, 'count', jsonb_array_length(v_ids));
end $$;

-- ---------------------------------------------------------------- grants
grant select on public.expense_categories to authenticated;
grant execute on function public.rpc_create_expense_category(text) to authenticated;
grant execute on function public.rpc_create_expense(uuid, text, text, numeric,
  date, uuid, text, uuid) to authenticated;
grant execute on function public.rpc_receive_customer_supplies_multi(
  uuid, jsonb, date, text, text) to authenticated;

-- الفلتر في شاشة المصروفات بيدوّر بالاسم، فالقراءة مفتوحة لأي حد شايف المصروفات.
drop policy if exists expense_categories_read on public.expense_categories;
create policy expense_categories_read on public.expense_categories
  for select to authenticated using (true);
