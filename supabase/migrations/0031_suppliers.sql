-- =============================================================================
-- 0031 — Suppliers, each with its own running account
--
-- Until now a purchase carried the supplier as free text (`purchases.supplier`)
-- and always paid cash out of the till, so there was no way to buy on credit or
-- see what the factory still owes. This adds a real supplier register plus a
-- supplier ledger with the same shape as the customer one:
--
--   purchases        -> what we owe        (credit side of the supplier account)
--   supplier_payments-> what we paid       (debit side)
--
-- Balances are never stored; v_supplier_balances aggregates the two, the same
-- way v_customer_balances does. `purchases.supplier` stays as the printed name,
-- so old rows and the printed purchase sheet keep working, and supplier_id is
-- added beside it.
-- =============================================================================

-- ---------------------------------------------------------------------- table
create table if not exists public.suppliers (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  phone      text,
  phone2     text,
  address    text,
  notes      text,
  is_active  boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create index if not exists suppliers_name_trgm_idx on public.suppliers using gin (name gin_trgm_ops);

create or replace trigger suppliers_touch
  before update on public.suppliers
  for each row execute function public.fn_touch();

-- -----------------------------------------------------------------------------
-- Payments to a supplier. Separate from financial_transactions because a
-- supplier payment is the other half of a purchase: the till movement records
-- the money leaving, this records which debt it settled.
-- -----------------------------------------------------------------------------
create table if not exists public.supplier_payments (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique,
  supplier_id   uuid not null references public.suppliers (id),
  account_id    uuid not null references public.financial_accounts (id),
  payment_date  date not null default current_date,
  amount        numeric(14,2) not null check (amount > 0),
  method_code   text check (method_code in ('cash', 'cheque', 'bank_transfer')),
  reference_no  text,
  notes         text,
  status        text not null default 'active' check (status in ('active', 'void')),
  void_reason   text,
  idempotency_key text,
  request_hash  text,
  created_by    uuid,
  created_at    timestamptz not null default now()
);

create index if not exists supplier_payments_supplier_idx on public.supplier_payments (supplier_id);
create index if not exists supplier_payments_date_idx on public.supplier_payments (payment_date);

-- -----------------------------------------------------------------------------
-- purchases: which supplier, and whether it was paid now or on account.
-- `paid_now` is the part settled at purchase time; the rest is credit.
-- -----------------------------------------------------------------------------
alter table public.purchases
  add column if not exists supplier_id uuid references public.suppliers (id),
  add column if not exists paid_now    numeric(14,2) not null default 0;

create index if not exists purchases_supplier_idx on public.purchases (supplier_id);

-- The ledger source needs its own value: a purchase paid later is not an
-- 'expense' and not a 'manual' movement.
alter table public.financial_transactions
  drop constraint if exists financial_transactions_source_type_check;
alter table public.financial_transactions
  add constraint financial_transactions_source_type_check
  check (source_type in ('expense', 'purchase', 'customer_payment',
                         'worker_payment', 'transfer', 'manual',
                         'opening', 'reversal', 'salary', 'supplier_payment'));

-- ------------------------------------------------------------------ permissions
insert into public.permissions (key, module, description_ar) values
  ('supplier.view',    'supplier', 'عرض الموردين'),
  ('supplier.create',  'supplier', 'إضافة مورد'),
  ('supplier.edit',    'supplier', 'تعديل مورد'),
  ('supplier.payment.create', 'supplier', 'سداد للمورد'),
  ('supplier.payment.void',   'supplier', 'إلغاء سداد مورد'),
  ('supplier.financial.view', 'supplier', 'عرض حساب المورد')
on conflict (key) do update set
  module = excluded.module,
  description_ar = excluded.description_ar;

insert into public.role_permissions (role_id, permission_key)
select r.id, v.permission_key
from (values
  ('factory_manager',  'supplier.view'),
  ('factory_manager',  'supplier.create'),
  ('factory_manager',  'supplier.edit'),
  ('factory_manager',  'supplier.payment.create'),
  ('factory_manager',  'supplier.payment.void'),
  ('factory_manager',  'supplier.financial.view'),
  ('accountant',       'supplier.view'),
  ('accountant',       'supplier.create'),
  ('accountant',       'supplier.edit'),
  ('accountant',       'supplier.payment.create'),
  ('accountant',       'supplier.payment.void'),
  ('accountant',       'supplier.financial.view'),
  ('storekeeper',      'supplier.view'),
  ('production_manager','supplier.view')
) as v(role_code, permission_key)
join public.roles r on r.code = v.role_code
on conflict do nothing;

-- ------------------------------------------------------------------------ RLS
alter table public.suppliers          enable row level security;
alter table public.supplier_payments  enable row level security;

grant select on public.suppliers to authenticated;
grant select on public.supplier_payments to authenticated;

drop policy if exists read_suppliers on public.suppliers;
create policy read_suppliers on public.suppliers
  for select to authenticated
  using (public.has_permission('supplier.view'));

drop policy if exists read_supplier_payments on public.supplier_payments;
create policy read_supplier_payments on public.supplier_payments
  for select to authenticated
  using (public.has_permission('supplier.financial.view'));

-- ----------------------------------------------------------------------- views
create or replace view public.v_supplier_balances as
with pur as (
  select supplier_id,
         coalesce(sum(items_total + shipping), 0) as purchases_total,
         coalesce(sum(paid_now), 0)               as paid_at_purchase
  from public.purchases
  where status = 'active' and supplier_id is not null
  group by supplier_id
), pay as (
  select supplier_id, coalesce(sum(amount), 0) as total
  from public.supplier_payments
  where status = 'active'
  group by supplier_id
)
select
  s.id as supplier_id,
  s.code,
  s.name,
  coalesce(pur.purchases_total, 0)                                  as purchases_total,
  coalesce(pur.paid_at_purchase, 0) + coalesce(pay.total, 0)        as paid_total,
  coalesce(pur.purchases_total, 0)
    - coalesce(pur.paid_at_purchase, 0)
    - coalesce(pay.total, 0)                                        as outstanding_balance
from public.suppliers s
left join pur on pur.supplier_id = s.id
left join pay on pay.supplier_id = s.id;

create or replace view public.v_ui_suppliers as
  select
    s.id,
    s.code,
    s.name,
    s.phone,
    s.phone2,
    s.address,
    s.notes,
    s.is_active,
    s.created_at,
    coalesce(b.purchases_total, 0)       as purchases_total,
    coalesce(b.paid_total, 0)            as paid_total,
    coalesce(b.outstanding_balance, 0)   as outstanding_balance,
    coalesce(b.outstanding_balance, 0)   as outstanding_total
  from public.suppliers s
  left join public.v_supplier_balances b on b.supplier_id = s.id;

alter view public.v_supplier_balances set (security_invoker = true);
alter view public.v_ui_suppliers    set (security_invoker = true);
grant select on public.v_supplier_balances to authenticated;
grant select on public.v_ui_suppliers    to authenticated;

-- =============================================================================
-- RPCs
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_create_supplier(p, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_supplier(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.suppliers;
begin
  perform public.fn_require('supplier.create');

  v_prev := public.fn_replay('rpc_create_supplier', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'supplier name is required');
  end if;

  insert into public.suppliers (code, name, phone, phone2, address, notes, created_by)
  values (
    public.fn_next_code('SUP'),
    btrim(p ->> 'name'),
    nullif(btrim(coalesce(p ->> 'phone', '')), ''),
    nullif(btrim(coalesce(p ->> 'phone2', '')), ''),
    nullif(btrim(coalesce(p ->> 'address', '')), ''),
    nullif(btrim(coalesce(p ->> 'notes', '')), ''),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'suppliers', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_supplier', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_supplier(p_id, p_patch, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_supplier(p_id uuid, p_patch jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.suppliers;
  v_new public.suppliers;
begin
  perform public.fn_require('supplier.edit');

  select * into v_old from public.suppliers where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'supplier not found');
  end if;

  update public.suppliers set
    name      = coalesce(nullif(btrim(coalesce(p_patch ->> 'name', '')), ''), name),
    phone     = case when p_patch ? 'phone'
                     then nullif(btrim(coalesce(p_patch ->> 'phone', '')), '') else phone end,
    phone2    = case when p_patch ? 'phone2'
                     then nullif(btrim(coalesce(p_patch ->> 'phone2', '')), '') else phone2 end,
    address   = case when p_patch ? 'address'
                     then nullif(btrim(coalesce(p_patch ->> 'address', '')), '') else address end,
    notes     = case when p_patch ? 'notes'
                     then nullif(btrim(coalesce(p_patch ->> 'notes', '')), '') else notes end,
    is_active = coalesce((p_patch ->> 'is_active')::boolean, is_active),
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'suppliers', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_pay_supplier(p, p_key)
--
-- One movement out of the till plus one row that says which debt it settled.
-- The till movement is what v_account_balances sees; the row is what
-- v_supplier_balances sees. Both are written here so they cannot drift.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_pay_supplier(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(p);
  v_prev   jsonb;
  v_row    public.supplier_payments;
  v_sup    public.suppliers;
  v_amount numeric := public.fn_money(coalesce((p ->> 'amount')::numeric, 0));
  v_date   date := coalesce(nullif(p ->> 'date', '')::date, current_date);
  v_account uuid := nullif(p ->> 'account', '')::uuid;
  v_method text := nullif(p ->> 'method', '');
begin
  perform public.fn_require('supplier.payment.create');

  v_prev := public.fn_replay('rpc_pay_supplier', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'the amount must be greater than zero');
  end if;
  if v_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the paying account');
  end if;

  select * into v_sup from public.suppliers where id = (p ->> 'supplier')::uuid;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'supplier not found');
  end if;

  perform public.fn_assert_funds(v_account, -v_amount);

  insert into public.supplier_payments
    (code, supplier_id, account_id, payment_date, amount, method_code,
     reference_no, notes, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('SPY'), v_sup.id, v_account, v_date, v_amount, v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p ->> 'reference', '')), '') end,
     nullif(btrim(coalesce(p ->> 'notes', '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_row;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description, method_code,
     reference_no, source_type, source_id, created_by)
  values
    (v_account, v_date, 'out', v_amount,
     'سداد للمورد ' || v_sup.name || ' — ' || v_row.code,
     v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p ->> 'reference', '')), '') end,
     'supplier_payment', v_row.id, auth.uid());

  perform public.fn_audit('insert', 'supplier_payments', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_pay_supplier', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_void_supplier_payment(p_id, p_reason, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_void_supplier_payment(p_id uuid, p_reason text, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.supplier_payments;
  v_new public.supplier_payments;
  v_txn public.financial_transactions;
begin
  perform public.fn_require('supplier.payment.void');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.supplier_payments where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'payment not found');
  end if;
  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this payment is already void');
  end if;

  update public.supplier_payments set status = 'void', void_reason = btrim(p_reason)
   where id = p_id returning * into v_new;

  select * into v_txn from public.financial_transactions
   where source_type = 'supplier_payment' and source_id = p_id and reverses_id is null limit 1;
  if found then
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, reverses_id, created_by)
    values (v_txn.account_id, current_date, 'in', v_txn.amount,
            'إلغاء سداد مورد: ' || coalesce(v_txn.description, ''),
            'reversal', v_txn.id, v_txn.id, auth.uid());
  end if;

  perform public.fn_audit('void', 'supplier_payments', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

-- The old 10-argument version must go: adding parameters to `create or replace`
-- would create an overload, and a 10-argument call would then be ambiguous.
drop function if exists public.rpc_purchase_supplies(
  uuid, date, jsonb, numeric, text, uuid, text, text, jsonb, text
);

-- -----------------------------------------------------------------------------
-- rpc_purchase_supplies — redefined with two extra trailing parameters so a
-- credit purchase posts one till movement for the part paid and leaves the rest
-- on the supplier's account. Defaults keep every existing caller working
-- unchanged: with no p_supplier_id the function behaves exactly as before and
-- pays the full total.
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
  v_paid      numeric;
  v_sup       public.suppliers;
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

  /* On a credit purchase only the part paid now leaves the till; the rest is a
     debt on the supplier. Cash purchases leave v_paid at the full total, which
     is the behaviour every existing caller already expects. */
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
    if v_paid > 0 and p_account is null then
      perform public.fn_raise('E_REQUIRED', 'pick the paying account for the part paid now');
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

grant execute on function public.rpc_purchase_supplies(
  uuid, date, jsonb, numeric, text, uuid, text, text, jsonb, text, uuid, numeric
) to authenticated;

grant execute on function public.rpc_create_supplier(jsonb, text) to authenticated;
grant execute on function public.rpc_update_supplier(uuid, jsonb, text) to authenticated;
grant execute on function public.rpc_pay_supplier(jsonb, text) to authenticated;
grant execute on function public.rpc_void_supplier_payment(uuid, text, text) to authenticated;
