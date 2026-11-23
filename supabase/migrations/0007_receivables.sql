-- =============================================================================
-- 0007 — Customer receivables: invoices, credit notes, payments, allocations
--
-- v_customer_balances is the contract the UI reads:
--   invoiced_total, credit_notes_total, payments_total, allocated_total,
--   ledger_balance, outstanding_balance, unallocated_advance
-- =============================================================================

create table if not exists public.invoices (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  customer_id uuid not null references public.customers (id),
  order_id    uuid references public.production_orders (id),
  invoice_date date not null default current_date,
  due_date    date,
  subtotal    numeric(14,2) not null default 0,
  notes       text,
  status      text not null default 'active' check (status in ('active', 'void')),
  void_reason text,
  idempotency_key text,
  request_hash text,
  created_by  uuid,
  created_at  timestamptz not null default now()
);

create index if not exists invoices_customer_idx on public.invoices (customer_id);

create table if not exists public.invoice_lines (
  id         uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices (id) on delete cascade,
  description text not null,
  quantity   numeric(14,3) not null default 1,
  unit_price numeric(14,2) not null default 0,
  amount     numeric(14,2) generated always as (round(quantity * unit_price, 2)) stored
);

create table if not exists public.credit_notes (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  customer_id uuid not null references public.customers (id),
  invoice_id  uuid references public.invoices (id),
  note_date   date not null default current_date,
  amount      numeric(14,2) not null check (amount > 0),
  reason      text,
  status      text not null default 'active' check (status in ('active', 'void')),
  void_reason text,
  idempotency_key text,
  created_by  uuid,
  created_at  timestamptz not null default now()
);

create index if not exists credit_notes_customer_idx on public.credit_notes (customer_id);

-- A payment is money received. It may be allocated to invoices later, so the
-- amount and the allocation are separate facts.
create table if not exists public.customer_payments (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  customer_id uuid not null references public.customers (id),
  account_id  uuid not null references public.financial_accounts (id),
  amount      numeric(14,2) not null check (amount > 0),
  payment_date date not null default current_date,
  method_code text check (method_code in ('cash', 'cheque', 'bank_transfer')),
  reference_no text,
  cheque_due_date date,
  notes       text,
  status      text not null default 'active' check (status in ('active', 'void')),
  void_reason text,
  idempotency_key text,
  request_hash text,
  created_by  uuid,
  created_at  timestamptz not null default now()
);

create index if not exists customer_payments_customer_idx on public.customer_payments (customer_id);

create table if not exists public.payment_allocations (
  id         uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.customer_payments (id) on delete cascade,
  invoice_id uuid not null references public.invoices (id) on delete cascade,
  amount     numeric(14,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  unique (payment_id, invoice_id)
);

-- -----------------------------------------------------------------------------
-- The receivables view. Voided documents are excluded everywhere so a reversal
-- reads as if it never happened.
-- -----------------------------------------------------------------------------
create or replace view public.v_customer_balances as
with inv as (
  select customer_id, coalesce(sum(subtotal), 0) as total
  from public.invoices
  where status = 'active'
  group by customer_id
), cn as (
  select customer_id, coalesce(sum(amount), 0) as total
  from public.credit_notes
  where status = 'active'
  group by customer_id
), pay as (
  select customer_id, coalesce(sum(amount), 0) as total
  from public.customer_payments
  where status = 'active'
  group by customer_id
), alloc as (
  select p.customer_id, coalesce(sum(a.amount), 0) as total
  from public.payment_allocations a
  join public.customer_payments p on p.id = a.payment_id and p.status = 'active'
  group by p.customer_id
)
select
  c.id   as customer_id,
  c.code,
  c.name,
  coalesce(inv.total, 0)                              as invoiced_total,
  coalesce(cn.total, 0)                               as credit_notes_total,
  coalesce(pay.total, 0)                              as payments_total,
  coalesce(alloc.total, 0)                            as allocated_total,
  coalesce(inv.total, 0) - coalesce(cn.total, 0)      as ledger_balance,
  coalesce(inv.total, 0) - coalesce(cn.total, 0) - coalesce(alloc.total, 0)
                                                      as outstanding_balance,
  coalesce(pay.total, 0) - coalesce(alloc.total, 0)   as unallocated_advance
from public.customers c
left join inv   on inv.customer_id = c.id
left join cn    on cn.customer_id = c.id
left join pay   on pay.customer_id = c.id
left join alloc on alloc.customer_id = c.id;
