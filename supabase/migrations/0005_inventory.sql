-- =============================================================================
-- 0005 — Inventory ledger
--
-- One append-only table holds every movement. `ownership` is what separates
-- customer-owned fabric from factory stock: the same item can exist twice, once
-- owned by a customer and once by the factory, and they never net against each
-- other. `reverses_id` points at the row being undone, so a reversal is itself a
-- row rather than an update.
-- =============================================================================

create table if not exists public.inventory_transactions (
  id                 uuid primary key default gen_random_uuid(),
  seq                bigserial not null,
  transaction_date   date not null default current_date,
  txn_type           text not null
                       check (txn_type in ('receipt', 'issue', 'consumption', 'return',
                                           'adjustment', 'transfer', 'opening')),
  direction          text not null check (direction in ('in', 'out')),
  item_id            uuid not null references public.items (id),
  warehouse_id       uuid not null references public.warehouses (id),
  quantity           numeric(14,3) not null check (quantity > 0),
  unit               text not null,
  unit_cost          numeric(14,2),
  ownership          text not null default 'factory'
                       check (ownership in ('factory', 'customer')),
  customer_id        uuid references public.customers (id),
  production_order_id uuid references public.production_orders (id),
  source_type        text not null
                       check (source_type in ('customer_receipt', 'purchase', 'production',
                                              'customer_return', 'manual', 'transfer',
                                              'opening', 'reversal')),
  source_id          uuid,
  transfer_group_id  uuid,
  reverses_id        uuid references public.inventory_transactions (id),
  notes              text,
  idempotency_key    text,
  request_hash       text,
  created_by         uuid,
  created_at         timestamptz not null default now(),

  -- customer-owned stock must say whose it is
  constraint inventory_customer_required
    check (ownership <> 'customer' or customer_id is not null)
);

create index if not exists inventory_item_idx on public.inventory_transactions (item_id);
create index if not exists inventory_order_idx on public.inventory_transactions (production_order_id);
create index if not exists inventory_date_idx on public.inventory_transactions (transaction_date);
create unique index if not exists inventory_idempotency_idx
  on public.inventory_transactions (idempotency_key) where idempotency_key is not null;

-- Customer fabric is tracked separately because it is not the factory's stock:
-- it belongs to a customer and can only be consumed by that customer's orders.
create table if not exists public.fabric_movements (
  id              uuid primary key default gen_random_uuid(),
  movement_type   text not null
                    check (movement_type in ('receipt', 'consumption', 'return', 'adjustment')),
  customer_id     uuid not null references public.customers (id),
  movement_date   date not null default current_date,
  notes           text,
  idempotency_key text,
  request_hash    text,
  created_by      uuid,
  created_at      timestamptz not null default now()
);

create unique index if not exists fabric_movements_idempotency_idx
  on public.fabric_movements (idempotency_key) where idempotency_key is not null;

create table if not exists public.fabric_movement_lines (
  id                 uuid not null default gen_random_uuid() primary key,
  movement_id        uuid not null references public.fabric_movements (id) on delete cascade,
  item_id            uuid not null references public.items (id),
  color              text,
  meters             numeric(14,3) not null check (meters > 0),
  production_order_id uuid references public.production_orders (id)
);

create index if not exists fabric_movement_lines_movement_idx
  on public.fabric_movement_lines (movement_id);

-- -----------------------------------------------------------------------------
-- Balance view. Signed sum: in adds, out subtracts. Grouped by ownership so
-- customer stock and factory stock never mix.
-- -----------------------------------------------------------------------------
create or replace view public.v_supply_stock as
  select
    i.id                                   as item_id,
    i.code,
    i.name,
    i.category,
    i.base_unit,
    coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0) as quantity,
    coalesce(max(t.unit_cost), 0)          as last_cost,
    i.min_quantity,
    case
      when i.min_quantity is null then false
      else coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
           <= i.min_quantity
    end                                    as low
  from public.items i
  left join public.inventory_transactions t
    on t.item_id = i.id
   and t.ownership = 'factory'
  where i.is_active
    and i.category <> 'fabric'
  group by i.id, i.code, i.name, i.category, i.base_unit, i.min_quantity;

create or replace view public.v_customer_fabric as
  select
    t.customer_id,
    t.item_id,
    coalesce(max(fml.color), null) as color,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as meters
  from public.inventory_transactions t
  left join public.fabric_movement_lines fml
    on fml.item_id = t.item_id and fml.production_order_id = t.production_order_id
  where t.ownership = 'customer'
  group by t.customer_id, t.item_id
  having sum(case when t.direction = 'in' then t.quantity else -t.quantity end) <> 0;
