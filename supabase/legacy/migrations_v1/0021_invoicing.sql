-- 0021 — customer invoicing: invoices, payments, allocations, credit notes.
--
-- Why this exists: the reference app bills customers through real documents
-- (فاتورة / دفعة / إشعار دائن) and every order's "المفوتر" line reads from
-- them. We had no invoice tables at all — receivables were guessed as
-- (delivered × piece_price) − cash received, which cannot express a partial
-- invoice, an unallocated advance, or a credit note.
--
-- Design decisions, all forced by the reference UI:
--   * An invoice carries a header amount and a free-text description, not
--     line items. That is exactly what the reference form collects
--     (التاريخ / المبلغ / البيان), and the header is what the statement prints.
--     invoice_lines exists for the optional link to production orders, so an
--     invoice can be traced back to the work that earned it.
--   * A payment is cash that arrived. It is allocated to invoices separately,
--     so a payment can sit unallocated (سلفة غير مخصصة) until someone decides
--     which invoice it settles. That is the whole point of that KPI.
--   * Payments and credit notes both move money out of the receivable, but a
--     credit note is a document (with a reason), not a receipt.

-- ---------------------------------------------------------------- invoices
create table if not exists public.invoices (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  customer_id uuid not null references public.customers(id) on delete restrict,
  invoice_date date not null default public.fn_today(),
  amount numeric(14,2) not null check (amount > 0),
  description text,
  status text not null default 'open' check (status in ('open', 'void')),
  void_reason text,
  idempotency_key text unique,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists invoices_customer_idx on public.invoices (customer_id, invoice_date desc);

-- Optional: which orders this invoice bills. Kept as lines so one invoice can
-- cover several orders, and so "المفوتر" per order is a simple aggregate.
create table if not exists public.invoice_lines (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id) on delete cascade,
  production_order_id uuid references public.production_orders(id) on delete set null,
  amount numeric(14,2) not null check (amount > 0)
);
create index if not exists invoice_lines_invoice_idx on public.invoice_lines (invoice_id);
create index if not exists invoice_lines_order_idx on public.invoice_lines (production_order_id);

-- ---------------------------------------------------------------- payments
create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  customer_id uuid not null references public.customers(id) on delete restrict,
  account_id uuid not null references public.financial_accounts(id) on delete restrict,
  amount numeric(14,2) not null check (amount > 0),
  payment_date date not null default public.fn_today(),
  receipt_no text,
  notes text,
  status text not null default 'open' check (status in ('open', 'void')),
  void_reason text,
  idempotency_key text unique,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists payments_customer_idx on public.payments (customer_id, payment_date desc);

create table if not exists public.payment_allocations (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.payments(id) on delete cascade,
  invoice_id uuid not null references public.invoices(id) on delete restrict,
  amount numeric(14,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  unique (payment_id, invoice_id)
);
create index if not exists payment_allocations_invoice_idx on public.payment_allocations (invoice_id);

-- ---------------------------------------------------------------- credit notes
create table if not exists public.credit_notes (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  customer_id uuid not null references public.customers(id) on delete restrict,
  invoice_id uuid references public.invoices(id) on delete set null,
  amount numeric(14,2) not null check (amount > 0),
  note_date date not null default public.fn_today(),
  reason text not null,
  status text not null default 'open' check (status in ('open', 'void')),
  void_reason text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists credit_notes_customer_idx on public.credit_notes (customer_id, note_date desc);

-- ---------------------------------------------------------------- purchases
-- A purchase now says who it was bought for. NULL = general factory stock
-- (overhead, spread across orders); set = charged straight to that order's
-- cost, which is what the reference's "لأمر" selector does.
alter table public.inventory_transactions
  add column if not exists purchase_invoice_id uuid;

-- Marks the expense a purchase document produced. The costing view needs this
-- to tell a purchase apart from a hand-entered expense: a purchase is already
-- accounted for as materials + shipping, so counting its expense row too would
-- charge the order twice.
alter table public.expenses
  add column if not exists purchase_invoice_id uuid;

create table if not exists public.purchase_invoices (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  supplier text,
  production_order_id uuid references public.production_orders(id) on delete set null,
  account_id uuid not null references public.financial_accounts(id) on delete restrict,
  purchase_date date not null default public.fn_today(),
  shipping numeric(14,2) not null default 0 check (shipping >= 0),
  notes text,
  status text not null default 'open' check (status in ('open', 'void')),
  void_reason text,
  idempotency_key text unique,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists purchase_invoices_order_idx on public.purchase_invoices (production_order_id);

create table if not exists public.purchase_invoice_lines (
  id uuid primary key default gen_random_uuid(),
  purchase_invoice_id uuid not null references public.purchase_invoices(id) on delete cascade,
  item_id uuid not null references public.items(id) on delete restrict,
  quantity numeric(14,3) not null check (quantity > 0),
  unit_cost numeric(14,2) not null check (unit_cost >= 0),
  amount numeric(14,2) not null check (amount >= 0)
);
create index if not exists purchase_invoice_lines_inv_idx
  on public.purchase_invoice_lines (purchase_invoice_id);

-- ---------------------------------------------------------------- receivables
-- One row per customer with the four figures the reference shows. Every number
-- is an aggregate over documents; nothing is stored, so a void immediately
-- corrects the balance.
create or replace view public.v_customer_accounts as
select c.id as customer_id, c.code, c.name,
       coalesce(inv.total, 0)   as invoiced_total,
       coalesce(pay.total, 0)   as paid_total,
       coalesce(pay.total, 0) - coalesce(alloc.total, 0) as unallocated_total,
       coalesce(inv.total, 0) - coalesce(alloc.total, 0) - coalesce(cn.total, 0)
         as outstanding_total
  from public.customers c
  left join lateral (
    select sum(amount) as total from public.invoices
     where customer_id = c.id and status = 'open'
  ) inv on true
  left join lateral (
    select sum(amount) as total from public.payments
     where customer_id = c.id and status = 'open'
  ) pay on true
  left join lateral (
    select sum(pa.amount) as total
      from public.payment_allocations pa
      join public.payments p on p.id = pa.payment_id and p.status = 'open'
      join public.invoices i on i.id = pa.invoice_id and i.status = 'open'
     where p.customer_id = c.id
  ) alloc on true
  left join lateral (
    select sum(amount) as total from public.credit_notes
     where customer_id = c.id and status = 'open'
  ) cn on true;

-- Per-invoice settlement state, for the invoices tab.
create or replace view public.v_invoice_status as
select i.id, i.code, i.customer_id, i.invoice_date, i.amount, i.description, i.status,
       coalesce(alloc.paid, 0) as paid_amount,
       coalesce(cn.total, 0) as credited_amount,
       i.amount - coalesce(alloc.paid, 0) - coalesce(cn.total, 0) as remaining_amount
  from public.invoices i
  left join lateral (
    select sum(pa.amount) as paid
      from public.payment_allocations pa
      join public.payments p on p.id = pa.payment_id and p.status = 'open'
     where pa.invoice_id = i.id
  ) alloc on true
  left join lateral (
    select sum(amount) as total from public.credit_notes
     where invoice_id = i.id and status = 'open'
  ) cn on true;

-- ---------------------------------------------------------------- costing
-- Rebuilt so the money lines the reference shows are actually fed:
--   materials  = factory-owned stock issued to this order, valued at the unit
--                cost it was bought at (customer-owned stock carries no cost)
--   shipping   = the shipping field on this order's purchase invoices
--   invoiced   = what customers have actually been billed for this order
-- The column list grows, and `create or replace view` may only append, so the
-- view is dropped and rebuilt. It has no dependents.
drop view if exists public.v_order_costing;

create or replace view public.v_order_costing as
select o.id as order_id,
       o.code,
       o.quantity,
       o.piece_price,
       o.quantity * o.piece_price::numeric as expected_revenue,
       coalesce(dv.qty, 0::numeric) as delivered_qty,
       coalesce(rt.qty, 0::numeric) as returned_qty,
       (coalesce(dv.qty, 0::numeric) - coalesce(rt.qty, 0::numeric))
         * o.piece_price::numeric as actual_revenue,
       coalesce(wg.amount, 0::numeric) as wages,
       coalesce(ex.amount, 0::numeric) as direct_expenses,
       coalesce(mat.amount, 0::numeric) as materials,
       coalesce(shp.amount, 0::numeric) as shipping,
       coalesce(bill.amount, 0::numeric) as invoiced,
       coalesce(wg.amount, 0::numeric) + coalesce(ex.amount, 0::numeric)
         + coalesce(mat.amount, 0::numeric) + coalesce(shp.amount, 0::numeric)
         as total_cost
  from public.production_orders o
  left join lateral (
    select sum(l.quantity) as qty from public.delivery_lines l
      join public.deliveries d on d.id = l.delivery_id
     where d.order_id = o.id
  ) dv on true
  left join lateral (
    select sum(r.quantity) as qty from public.customer_returns r
     where r.order_id = o.id
  ) rt on true
  left join lateral (
    select sum(wa.wage_amount::numeric) as amount from public.work_assignments wa
     where wa.order_id = o.id and wa.received_at is not null
  ) wg on true
  left join lateral (
    /* Hand-entered expenses only. A purchase document's expense row is
       excluded because the purchase is already counted as materials +
       shipping above; counting it here would charge the order twice. */
    select sum(e.amount::numeric) as amount from public.expenses e
     where e.production_order_id = o.id and e.reverses_id is null
       and e.purchase_invoice_id is null
  ) ex on true
  left join lateral (
    /* What this order consumed, two disjoint sources:
         - stock issued to it, valued at the cost it entered at
         - purchases bought straight for it, which by the reference's own
           rule ("سيبه فاضي لو الأصناف داخلة المخزن") never enter stock
       Issue rows carry a negative quantity, hence the leading minus. */
    select coalesce((
             select sum(-it.quantity * coalesce(it.unit_cost, 0))
               from public.inventory_transactions it
              where it.production_order_id = o.id
                and it.ownership = 'factory'
                and it.movement = 'issue'
           ), 0)
         + coalesce((
             select sum(pil.amount)
               from public.purchase_invoice_lines pil
               join public.purchase_invoices pi
                 on pi.id = pil.purchase_invoice_id and pi.status = 'open'
              where pi.production_order_id = o.id
           ), 0) as amount
  ) mat on true
  left join lateral (
    select sum(pi.shipping) as amount from public.purchase_invoices pi
     where pi.production_order_id = o.id and pi.status = 'open'
  ) shp on true
  left join lateral (
    select sum(il.amount) as amount
      from public.invoice_lines il
      join public.invoices i on i.id = il.invoice_id and i.status = 'open'
     where il.production_order_id = o.id
  ) bill on true;

-- ---------------------------------------------------------------- RLS
alter table public.invoices              enable row level security;
alter table public.invoice_lines         enable row level security;
alter table public.payments              enable row level security;
alter table public.payment_allocations   enable row level security;
alter table public.credit_notes          enable row level security;
alter table public.purchase_invoices     enable row level security;
alter table public.purchase_invoice_lines enable row level security;

do $$
declare t text;
begin
  foreach t in array array['invoices','invoice_lines','payments','payment_allocations',
                           'credit_notes','purchase_invoices','purchase_invoice_lines']
  loop
    execute format('drop policy if exists %I_select on public.%I', t, t);
    execute format('create policy %I_select on public.%I for select to authenticated using (true)', t, t);
  end loop;
end $$;

grant select on public.invoices, public.invoice_lines, public.payments,
  public.payment_allocations, public.credit_notes, public.purchase_invoices,
  public.purchase_invoice_lines, public.v_customer_accounts, public.v_invoice_status
  to authenticated;

-- ---------------------------------------------------------------- permissions
insert into public.permissions (code, group_ar, name_ar, sort_order) values
  ('customer.invoice.create',    'العملاء', 'إنشاء فاتورة',            25),
  ('customer.invoice.void',      'العملاء', 'إلغاء فاتورة',            26),
  ('customer.creditnote.create', 'العملاء', 'إنشاء إشعار دائن',        27),
  ('customer.creditnote.void',   'العملاء', 'إلغاء إشعار دائن',        28),
  ('customer.payment.create',    'العملاء', 'تسجيل تحصيل',             29),
  ('customer.payment.allocate',  'العملاء', 'تخصيص تحصيل',             30),
  ('customer.payment.void',      'العملاء', 'إلغاء تحصيل',             31)
on conflict (code) do nothing;

-- ============================================================ documents
-- Every write goes through here so the four receivables figures on the
-- customer screen can never disagree with the documents that produced them.

-- ---------------------------------------------------------------- invoice
create or replace function public.rpc_create_invoice(
  p_customer uuid, p_amount numeric, p_description text default null,
  p_date date default null, p_orders uuid[] default '{}', p_key text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text; v_n int;
begin
  perform public.fn_require_permission('customer.invoice.create');
  if p_customer is null then perform public.fn_raise('E_CUSTOMER_REQUIRED'); end if;
  if p_amount is null or p_amount <= 0 then perform public.fn_raise('E_AMOUNT_POSITIVE'); end if;

  if p_key is not null then
    select id into v_id from public.invoices where idempotency_key = p_key;
    if v_id is not null then return jsonb_build_object('id', v_id, 'replayed', true); end if;
  end if;

  v_code := public.fn_next_code('INV', 4);
  insert into public.invoices (code, customer_id, invoice_date, amount, description,
                               idempotency_key)
  values (v_code, p_customer, coalesce(p_date, public.fn_today()), p_amount,
          nullif(trim(p_description), ''), p_key)
  returning id into v_id;

  /* Orders split the invoice evenly unless the caller passes explicit amounts
     through invoice_lines later. Even split is what the reference form implies:
     it asks for one amount and one list of orders. */
  if coalesce(array_length(p_orders, 1), 0) > 0 then
    select count(*) into v_n from unnest(p_orders) o
     where exists (select 1 from public.production_orders where id = o
                    and customer_id = p_customer);
    if v_n > 0 then
      insert into public.invoice_lines (invoice_id, production_order_id, amount)
      select v_id, o, round(p_amount / v_n, 2) from unnest(p_orders) o
       where exists (select 1 from public.production_orders where id = o
                      and customer_id = p_customer);
    end if;
  end if;

  return jsonb_build_object('id', v_id, 'code', v_code, 'replayed', false);
end $$;

create or replace function public.rpc_void_invoice(p_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.fn_require_permission('customer.invoice.void');
  if coalesce(trim(p_reason), '') = '' then perform public.fn_raise('E_REASON_REQUIRED'); end if;
  if not exists (select 1 from public.invoices where id = p_id) then
    perform public.fn_raise('E_NOT_FOUND', 'invoice');
  end if;
  if exists (select 1 from public.invoices where id = p_id and status = 'void') then
    perform public.fn_raise('E_ALREADY_VOID');
  end if;
  /* Money already allocated against it would silently vanish from the
     customer's balance, so the allocations have to be released first. */
  if exists (select 1 from public.payment_allocations pa
               join public.payments p on p.id = pa.payment_id and p.status = 'open'
              where pa.invoice_id = p_id) then
    perform public.fn_raise('E_INVOICE_HAS_PAYMENTS');
  end if;

  update public.invoices set status = 'void', void_reason = trim(p_reason) where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- payment
create or replace function public.rpc_record_payment(
  p_customer uuid, p_account uuid, p_amount numeric, p_date date default null,
  p_receipt_no text default null, p_notes text default null,
  p_invoice uuid default null, p_key text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text; v_left numeric;
begin
  perform public.fn_require_permission('customer.payment.create');
  if p_customer is null then perform public.fn_raise('E_CUSTOMER_REQUIRED'); end if;
  if p_amount is null or p_amount <= 0 then perform public.fn_raise('E_AMOUNT_POSITIVE'); end if;

  if p_key is not null then
    select id into v_id from public.payments where idempotency_key = p_key;
    if v_id is not null then return jsonb_build_object('id', v_id, 'replayed', true); end if;
  end if;

  v_code := public.fn_next_code('PAY', 4);
  insert into public.payments (code, customer_id, account_id, amount, payment_date,
                               receipt_no, notes, idempotency_key)
  values (v_code, p_customer, p_account, p_amount,
          coalesce(p_date, public.fn_today()), nullif(trim(p_receipt_no), ''),
          nullif(trim(p_notes), ''), p_key)
  returning id into v_id;

  /* The cash hits the drawer in the same breath, exactly like an expense.
     Negative because it leaves the account into the factory's hands. */
  insert into public.financial_transactions
    (account_id, amount, category, description, txn_date, customer_id, idempotency_key)
  values (p_account, -abs(p_amount), 'customer_payment',
          'تحصيل ' || v_code || coalesce(' — ' || nullif(trim(p_notes), ''), ''),
          coalesce(p_date, public.fn_today()), p_customer,
          case when p_key is null then null else p_key || ':cash' end);

  if p_invoice is not null then
    select i.amount - coalesce((
             select sum(pa.amount) from public.payment_allocations pa
               join public.payments p2 on p2.id = pa.payment_id and p2.status = 'open'
              where pa.invoice_id = i.id), 0)
         - coalesce((select sum(cn.amount) from public.credit_notes cn
                      where cn.invoice_id = i.id and cn.status = 'open'), 0)
      into v_left
      from public.invoices i
     where i.id = p_invoice and i.customer_id = p_customer and i.status = 'open';
    if v_left is null then perform public.fn_raise('E_NOT_FOUND', 'invoice'); end if;

    insert into public.payment_allocations (payment_id, invoice_id, amount)
    values (v_id, p_invoice, least(p_amount, greatest(v_left, 0)));
  end if;

  return jsonb_build_object('id', v_id, 'code', v_code, 'replayed', false);
end $$;

create or replace function public.rpc_allocate_payment(
  p_payment uuid, p_invoice uuid, p_amount numeric default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_pay public.payments; v_inv public.invoices; v_used numeric; v_left numeric;
        v_amount numeric;
begin
  perform public.fn_require_permission('customer.payment.allocate');

  select * into v_pay from public.payments where id = p_payment and status = 'open';
  if v_pay.id is null then perform public.fn_raise('E_NOT_FOUND', 'payment'); end if;

  select * into v_inv from public.invoices where id = p_invoice and status = 'open';
  if v_inv.id is null then perform public.fn_raise('E_NOT_FOUND', 'invoice'); end if;
  if v_inv.customer_id <> v_pay.customer_id then
    perform public.fn_raise('E_CUSTOMER_MISMATCH');
  end if;

  select coalesce(sum(amount), 0) into v_used
    from public.payment_allocations where payment_id = p_payment;
  v_left := v_pay.amount - v_used;
  if v_left <= 0 then perform public.fn_raise('E_PAYMENT_FULLY_ALLOCATED'); end if;

  v_amount := least(coalesce(p_amount, v_left), v_left);

  /* An invoice can only absorb what is still owed on it. */
  select v_inv.amount - coalesce((
           select sum(pa.amount) from public.payment_allocations pa
             join public.payments p on p.id = pa.payment_id and p.status = 'open'
            where pa.invoice_id = v_inv.id), 0)
         - coalesce((select sum(cn.amount) from public.credit_notes cn
                      where cn.invoice_id = v_inv.id and cn.status = 'open'), 0)
    into v_left;
  if v_left <= 0 then perform public.fn_raise('E_INVOICE_SETTLED'); end if;
  v_amount := least(v_amount, v_left);

  insert into public.payment_allocations (payment_id, invoice_id, amount)
  values (p_payment, p_invoice, v_amount)
  on conflict (payment_id, invoice_id)
    do update set amount = public.payment_allocations.amount + excluded.amount;

  return jsonb_build_object('ok', true, 'amount', v_amount);
end $$;

create or replace function public.rpc_void_payment(p_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_pay public.payments;
begin
  perform public.fn_require_permission('customer.payment.void');
  if coalesce(trim(p_reason), '') = '' then perform public.fn_raise('E_REASON_REQUIRED'); end if;

  select * into v_pay from public.payments where id = p_id;
  if v_pay.id is null then perform public.fn_raise('E_NOT_FOUND', 'payment'); end if;
  if v_pay.status = 'void' then perform public.fn_raise('E_ALREADY_VOID'); end if;

  update public.payments set status = 'void', void_reason = trim(p_reason) where id = p_id;
  delete from public.payment_allocations where payment_id = p_id;

  /* Put the cash back: a positive row cancels the negative one, and both stay
     visible in the ledger with their reasons. */
  insert into public.financial_transactions
    (account_id, amount, category, description, txn_date, customer_id)
  values (v_pay.account_id, abs(v_pay.amount), 'customer_payment',
          'إلغاء تحصيل ' || v_pay.code || ' — ' || trim(p_reason),
          public.fn_today(), v_pay.customer_id);

  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- credit note
create or replace function public.rpc_create_credit_note(
  p_customer uuid, p_amount numeric, p_reason text, p_invoice uuid default null,
  p_date date default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text;
begin
  perform public.fn_require_permission('customer.creditnote.create');
  if p_customer is null then perform public.fn_raise('E_CUSTOMER_REQUIRED'); end if;
  if p_amount is null or p_amount <= 0 then perform public.fn_raise('E_AMOUNT_POSITIVE'); end if;
  if coalesce(trim(p_reason), '') = '' then perform public.fn_raise('E_REASON_REQUIRED'); end if;

  if p_invoice is not null and not exists (
    select 1 from public.invoices where id = p_invoice
       and customer_id = p_customer and status = 'open') then
    perform public.fn_raise('E_NOT_FOUND', 'invoice');
  end if;

  v_code := public.fn_next_code('CN', 4);
  insert into public.credit_notes (code, customer_id, invoice_id, amount, note_date, reason)
  values (v_code, p_customer, p_invoice, p_amount,
          coalesce(p_date, public.fn_today()), trim(p_reason))
  returning id into v_id;

  return jsonb_build_object('id', v_id, 'code', v_code);
end $$;

create or replace function public.rpc_void_credit_note(p_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.fn_require_permission('customer.creditnote.void');
  if coalesce(trim(p_reason), '') = '' then perform public.fn_raise('E_REASON_REQUIRED'); end if;
  if not exists (select 1 from public.credit_notes where id = p_id) then
    perform public.fn_raise('E_NOT_FOUND', 'credit note');
  end if;
  if exists (select 1 from public.credit_notes where id = p_id and status = 'void') then
    perform public.fn_raise('E_ALREADY_VOID');
  end if;
  update public.credit_notes set status = 'void', void_reason = trim(p_reason) where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- issue cost
-- rpc_issue_supplies always wrote unit_cost = 0, which made every issued
-- material free: the order's "الخامات والمستلزمات" line could never move.
-- Factory stock is now issued at its weighted average cost; customer-owned
-- stock stays at zero because the customer bought it.
create or replace function public.rpc_issue_supplies(
  p_item uuid, p_warehouse uuid, p_quantity numeric, p_ownership text default 'factory',
  p_customer uuid default null, p_order uuid default null,
  p_date date default null, p_notes text default null, p_key text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_have numeric; v_avg numeric;
begin
  perform public.fn_require_permission('inventory.issue');
  if p_quantity is null or p_quantity <= 0 then perform public.fn_raise('E_QTY_POSITIVE'); end if;
  if p_ownership = 'customer' and p_customer is null then
    perform public.fn_raise('E_CUSTOMER_REQUIRED');
  end if;

  -- Issuing what is not in stock is a data-entry error, not a negative balance.
  select coalesce(sum(quantity), 0) into v_have
    from public.inventory_transactions
   where item_id = p_item and warehouse_id = p_warehouse
     and ownership = p_ownership
     and coalesce(customer_id, '00000000-0000-0000-0000-000000000000'::uuid)
         = coalesce(p_customer, '00000000-0000-0000-0000-000000000000'::uuid);
  if p_quantity > v_have then
    perform public.fn_raise('E_OVER_ISSUE', v_have::text);
  end if;

  if p_ownership = 'factory' then
    select case when coalesce(sum(quantity), 0) > 0
                then sum(quantity * coalesce(unit_cost, 0)) / sum(quantity)
                else 0 end
      into v_avg
      from public.inventory_transactions
     where item_id = p_item and warehouse_id = p_warehouse and ownership = 'factory';
    v_avg := coalesce(v_avg, 0);
  else
    v_avg := 0;
  end if;

  return public.rpc_move_stock(
    p_item, p_warehouse, -p_quantity, 'issue', p_ownership, p_customer, p_order, v_avg,
    p_notes, p_key);
end $$;

-- ---------------------------------------------------------------- purchases
-- One purchase document, many items, and — the part that was missing — an
-- optional order to charge it to. General purchases land in stock and are
-- spread as overhead; order purchases are that order's raw-material cost.
create or replace function public.rpc_create_purchase(
  p_account uuid, p_lines jsonb, p_supplier text default null,
  p_order uuid default null, p_shipping numeric default 0,
  p_date date default null, p_notes text default null, p_key text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text; v_line jsonb; v_items numeric := 0;
        v_qty numeric; v_cost numeric; v_item uuid; v_wh uuid; v_amt numeric; v_exp jsonb;
begin
  perform public.fn_require_permission('inventory.receive');
  perform public.fn_require_permission('expense.create');
  if p_account is null then perform public.fn_raise('E_ACCOUNT_REQUIRED'); end if;
  if coalesce(jsonb_array_length(p_lines), 0) = 0 then perform public.fn_raise('E_LINES_REQUIRED'); end if;
  if coalesce(p_shipping, 0) < 0 then perform public.fn_raise('E_AMOUNT_POSITIVE'); end if;

  if p_key is not null then
    select id into v_id from public.purchase_invoices where idempotency_key = p_key;
    if v_id is not null then return jsonb_build_object('id', v_id, 'replayed', true); end if;
  end if;

  select id into v_wh from public.warehouses where kind = 'factory_consumables' order by created_at limit 1;
  if v_wh is null then perform public.fn_raise('E_NOT_FOUND', 'warehouse'); end if;

  v_code := public.fn_next_code('PUR', 4);
  insert into public.purchase_invoices
    (code, supplier, production_order_id, account_id, purchase_date, shipping, notes,
     idempotency_key)
  values (v_code, nullif(trim(p_supplier), ''), p_order, p_account,
          coalesce(p_date, public.fn_today()), coalesce(p_shipping, 0),
          nullif(trim(p_notes), ''), p_key)
  returning id into v_id;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_item := (v_line ->> 'item')::uuid;
    v_qty  := (v_line ->> 'quantity')::numeric;
    v_cost := (v_line ->> 'unit_cost')::numeric;
    if v_qty is null or v_qty <= 0 then perform public.fn_raise('E_QTY_POSITIVE'); end if;
    if v_cost is null or v_cost < 0 then perform public.fn_raise('E_AMOUNT_POSITIVE'); end if;

    v_amt := round(v_qty * v_cost, 2);
    v_items := v_items + v_amt;

    insert into public.purchase_invoice_lines
      (purchase_invoice_id, item_id, quantity, unit_cost, amount)
    values (v_id, v_item, v_qty, v_cost, v_amt);

    /* Goods bought for a specific order are consumed by that order, so they
       never enter the factory warehouse — the reference says so on the form
       itself ("سيبه فاضي لو الأصناف داخلة المخزن"). General purchases are
       stock, and only they move a balance. */
    if p_order is null then
      perform public.rpc_move_stock(
        v_item, v_wh, v_qty, 'purchase', 'factory', null, null, v_cost,
        'مشتريات ' || v_code,
        case when p_key is null then null else p_key || ':stock:' || v_item::text end);
    end if;
  end loop;

  /* One expense for the whole document, tagged with the order so the order's
     direct cost and the factory's overhead both see it in the right place.
     It is stamped with the purchase id so the costing view can skip it —
     the same money is already counted as materials + shipping. */
  v_exp := public.rpc_create_expense(
    p_account, 'supplies',
    coalesce(nullif(trim(p_notes), ''), 'مشتريات مستلزمات ' || v_code),
    round(v_items + coalesce(p_shipping, 0), 2), p_date, p_order,
    case when p_key is null then null else p_key || ':expense' end);

  update public.expenses set purchase_invoice_id = v_id
   where id = (v_exp ->> 'id')::uuid;

  return jsonb_build_object('id', v_id, 'code', v_code, 'items_total', v_items,
                            'total', round(v_items + coalesce(p_shipping, 0), 2));
end $$;

create or replace function public.rpc_void_purchase(p_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_pi public.purchase_invoices; v_line record; v_wh uuid;
begin
  perform public.fn_require_permission('inventory.receive');
  if coalesce(trim(p_reason), '') = '' then perform public.fn_raise('E_REASON_REQUIRED'); end if;

  select * into v_pi from public.purchase_invoices where id = p_id;
  if v_pi.id is null then perform public.fn_raise('E_NOT_FOUND', 'purchase'); end if;
  if v_pi.status = 'void' then perform public.fn_raise('E_ALREADY_VOID'); end if;

  select id into v_wh from public.warehouses where kind = 'factory_consumables' order by created_at limit 1;

  /* Only general purchases put goods in stock, so only they have stock to
     take back out. An order purchase never touched a balance. */
  if v_pi.production_order_id is null then
    for v_line in select * from public.purchase_invoice_lines where purchase_invoice_id = p_id loop
      perform public.rpc_move_stock(
        v_line.item_id, v_wh, -v_line.quantity, 'adjustment', 'factory', null, null,
        v_line.unit_cost, 'إلغاء مشتريات ' || v_pi.code, null);
    end loop;
  end if;

  update public.purchase_invoices set status = 'void', void_reason = trim(p_reason)
   where id = p_id;

  return jsonb_build_object('ok', true);
end $$;
