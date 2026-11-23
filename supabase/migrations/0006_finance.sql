-- =============================================================================
-- 0006 — Finance ledger
--
-- Accounts hold no balance column. Balance is always sum(direction × amount)
-- plus the opening balance, computed by v_account_balances. That is what makes
-- a reversal trivial: insert the opposite row and point reverses_id at the
-- original. Nothing is ever updated in place.
-- =============================================================================

create table if not exists public.financial_accounts (
  id              uuid primary key default gen_random_uuid(),
  code            text not null unique,
  name            text not null,
  account_type    text not null default 'cash' check (account_type in ('cash', 'bank', 'other')),
  opening_balance numeric(14,2) not null default 0,
  allow_negative  boolean not null default false,
  is_active       boolean not null default true,
  created_by      uuid,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create or replace trigger financial_accounts_touch
  before update on public.financial_accounts
  for each row execute function public.fn_touch();

create table if not exists public.financial_transactions (
  id               uuid primary key default gen_random_uuid(),
  seq              bigserial not null,
  account_id       uuid not null references public.financial_accounts (id),
  transaction_date date not null default current_date,
  direction        text not null check (direction in ('in', 'out')),
  amount           numeric(14,2) not null check (amount > 0),
  description      text,
  method_code      text check (method_code in ('cash', 'cheque', 'bank_transfer')),
  reference_no     text,
  cheque_due_date  date,
  source_type      text not null
                     check (source_type in ('expense', 'purchase', 'customer_payment',
                                            'worker_payment', 'transfer', 'manual',
                                            'opening', 'reversal', 'salary')),
  source_id        uuid,
  transfer_group_id uuid,
  reverses_id      uuid references public.financial_transactions (id),
  idempotency_key  text,
  request_hash     text,
  created_by       uuid,
  created_at       timestamptz not null default now()
);

create index if not exists fin_txn_account_idx on public.financial_transactions (account_id);
create index if not exists fin_txn_date_idx on public.financial_transactions (transaction_date);
create index if not exists fin_txn_source_idx on public.financial_transactions (source_type, source_id);
create index if not exists fin_txn_transfer_idx on public.financial_transactions (transfer_group_id);
create unique index if not exists fin_txn_idempotency_idx
  on public.financial_transactions (idempotency_key) where idempotency_key is not null;

create or replace view public.v_account_balances as
  select
    a.id     as account_id,
    a.code,
    a.name,
    a.account_type,
    a.opening_balance,
    a.opening_balance
      + coalesce(sum(case when t.direction = 'in' then t.amount else -t.amount end), 0)
             as current_balance,
    count(t.id) as transaction_count
  from public.financial_accounts a
  left join public.financial_transactions t on t.account_id = a.id
  where a.is_active
  group by a.id, a.code, a.name, a.account_type, a.opening_balance;

-- -----------------------------------------------------------------------------
-- Expenses. `category_id` is a real FK, not free text. `status` plus
-- `void_reason` replace hard deletes so history stays readable.
-- -----------------------------------------------------------------------------
create table if not exists public.expenses (
  id                 uuid primary key default gen_random_uuid(),
  code               text not null unique,
  category_id        uuid not null references public.expense_categories (id),
  account_id         uuid not null references public.financial_accounts (id),
  amount             numeric(14,2) not null check (amount > 0),
  expense_date       date not null default current_date,
  description        text not null,
  production_order_id uuid references public.production_orders (id),
  machine_id         uuid references public.machines (id),
  method_code        text check (method_code in ('cash', 'cheque', 'bank_transfer')),
  reference_no       text,
  cheque_due_date    date,
  status             text not null default 'active' check (status in ('active', 'void')),
  void_reason        text,
  idempotency_key    text,
  request_hash       text,
  created_by         uuid,
  created_at         timestamptz not null default now()
);

create index if not exists expenses_date_idx on public.expenses (expense_date);
create index if not exists expenses_order_idx on public.expenses (production_order_id);
create unique index if not exists expenses_idempotency_idx
  on public.expenses (idempotency_key) where idempotency_key is not null;

-- -----------------------------------------------------------------------------
-- Purchases of factory supplies. Lines carry the unit cost; the header carries
-- shipping, which is added to the total but not to any single line.
-- -----------------------------------------------------------------------------
create table if not exists public.purchases (
  id                 uuid primary key default gen_random_uuid(),
  code               text not null unique,
  purchase_date      date not null default current_date,
  supplier           text,
  account_id         uuid not null references public.financial_accounts (id),
  items_total        numeric(14,2) not null default 0,
  shipping           numeric(14,2) not null default 0 check (shipping >= 0),
  shipping_description text,
  production_order_id uuid references public.production_orders (id),
  notes              text,
  method_code        text check (method_code in ('cash', 'cheque', 'bank_transfer')),
  reference_no       text,
  cheque_due_date    date,
  status             text not null default 'active' check (status in ('active', 'void')),
  void_reason        text,
  idempotency_key    text,
  request_hash       text,
  created_by         uuid,
  created_at         timestamptz not null default now()
);

create index if not exists purchases_date_idx on public.purchases (purchase_date);

create table if not exists public.purchase_lines (
  id          uuid primary key default gen_random_uuid(),
  purchase_id uuid not null references public.purchases (id) on delete cascade,
  item_id     uuid not null references public.items (id),
  quantity    numeric(14,3) not null check (quantity > 0),
  unit        text not null,
  unit_cost   numeric(14,2) not null check (unit_cost >= 0)
);

create index if not exists purchase_lines_purchase_idx on public.purchase_lines (purchase_id);

-- -----------------------------------------------------------------------------
-- Worker payouts. Wages accrue from accepted work; paying out is a separate
-- event that moves money out of an account.
-- -----------------------------------------------------------------------------
create table if not exists public.worker_payments (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  employee_id uuid not null references public.employees (id),
  account_id  uuid not null references public.financial_accounts (id),
  amount      numeric(14,2) not null check (amount > 0),
  period_from date,
  period_to   date,
  payment_date date not null default current_date,
  notes       text,
  idempotency_key text,
  request_hash text,
  created_by  uuid,
  created_at  timestamptz not null default now()
);

create index if not exists worker_payments_employee_idx on public.worker_payments (employee_id);
