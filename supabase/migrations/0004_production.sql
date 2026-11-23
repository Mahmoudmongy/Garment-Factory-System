-- =============================================================================
-- 0004 — Production: orders → bundles → assignments → receipts
--
-- The flow the reference implements:
--   1. an order is created with a quantity and a stage plan (rates per stage)
--   2. fabric is cut into bundles; each bundle carries a piece count
--   3. the foreman assigns a bundle at a stage to a worker
--   4. the foreman records what came back: accepted / rejected / rework
--   5. wages accrue per accepted piece at the stage rate
-- =============================================================================

create table if not exists public.production_orders (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  customer_id uuid not null references public.customers (id),
  model       text not null,
  unit_price  numeric(14,2) not null default 0 check (unit_price >= 0),
  quantity    integer not null default 0 check (quantity >= 0),
  order_date  date not null default current_date,
  due_date    date,
  status      text not null default 'open'
                check (status in ('open', 'completed', 'cancelled')),
  notes       text,
  template_id uuid references public.workflow_templates (id),
  closed_at   timestamptz,
  idempotency_key text,
  request_hash    text,
  created_by  uuid,
  created_at  timestamptz not null default now(),
  updated_by  uuid,
  updated_at  timestamptz not null default now()
);

create index if not exists production_orders_customer_idx on public.production_orders (customer_id);
create index if not exists production_orders_status_idx on public.production_orders (status);

create or replace trigger production_orders_touch
  before update on public.production_orders
  for each row execute function public.fn_touch();

-- Per-order stage plan. Copied from the template at creation time and then
-- editable per order, because rates are negotiated per job.
create table if not exists public.production_order_stages (
  order_id   uuid not null references public.production_orders (id) on delete cascade,
  seq        integer not null,
  stage_code text not null,
  name_ar    text not null,
  rate       numeric(14,2) not null default 0 check (rate >= 0),
  depends_on text[] not null default '{}',
  due_date   date,
  primary key (order_id, stage_code)
);

-- Bundles are the unit of work handed to a worker. `op_code` is the printable
-- code the foreman types/scans.
create table if not exists public.bundles (
  id         uuid primary key default gen_random_uuid(),
  order_id   uuid not null references public.production_orders (id) on delete cascade,
  op_code    text not null unique,
  quantity   integer not null check (quantity > 0),
  color      text,
  status     text not null default 'open'
               check (status in ('open', 'in_progress', 'done', 'held')),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists bundles_order_idx on public.bundles (order_id);

-- One row per "this bundle is at this stage with this worker".
create table if not exists public.work_assignments (
  id          uuid primary key default gen_random_uuid(),
  bundle_id   uuid not null references public.bundles (id) on delete cascade,
  stage_code  text not null,
  employee_id uuid not null references public.employees (id),
  quantity    integer not null check (quantity > 0),
  rate        numeric(14,2) not null default 0,
  assigned_at timestamptz not null default now(),
  status      text not null default 'open'
                check (status in ('open', 'received', 'cancelled')),
  cancelled_reason text,
  created_by  uuid,
  created_at  timestamptz not null default now()
);

create index if not exists work_assignments_employee_idx on public.work_assignments (employee_id);
create index if not exists work_assignments_bundle_idx on public.work_assignments (bundle_id);

-- What actually came back. Wage is derived from accepted pieces × rate.
create table if not exists public.work_receipts (
  id            uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.work_assignments (id) on delete cascade,
  accepted      integer not null default 0 check (accepted >= 0),
  rejected      integer not null default 0 check (rejected >= 0),
  rework        integer not null default 0 check (rework >= 0),
  amount        numeric(14,2) not null default 0,
  receipt_date  date not null default current_date,
  created_by    uuid,
  created_at    timestamptz not null default now()
);

create index if not exists work_receipts_assignment_idx on public.work_receipts (assignment_id);

-- Rejections broken down by reason, for the defects reports.
create table if not exists public.work_receipt_rejects (
  receipt_id  uuid not null references public.work_receipts (id) on delete cascade,
  reason_code text not null references public.reject_reasons (code),
  qty         integer not null check (qty > 0),
  primary key (receipt_id, reason_code)
);

-- Deliveries to the customer, which is what "delivered" counts in reports.
create table if not exists public.deliveries (
  id          uuid primary key default gen_random_uuid(),
  order_id    uuid not null references public.production_orders (id) on delete cascade,
  code        text not null unique,
  quantity    integer not null check (quantity > 0),
  delivery_date date not null default current_date,
  notes       text,
  created_by  uuid,
  created_at  timestamptz not null default now()
);

create index if not exists deliveries_order_idx on public.deliveries (order_id);
