-- =============================================================================
-- 0003 — Master data
--
-- Verified against the live reference: exact column names, exact enum values.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Customers. `op_letter` is the opening letter used to build bundle codes.
-- -----------------------------------------------------------------------------
create table if not exists public.customers (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  op_letter  text,
  phone      text,
  address    text,
  notes      text,
  is_active  boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create index if not exists customers_name_trgm_idx on public.customers using gin (name gin_trgm_ops);

create or replace trigger customers_touch
  before update on public.customers
  for each row execute function public.fn_touch();

-- -----------------------------------------------------------------------------
-- Employees. `status` is text ('active' | 'inactive'), not a boolean.
-- `craft_stages` lists the stage codes this worker is allowed to do.
-- -----------------------------------------------------------------------------
create table if not exists public.employees (
  id               uuid primary key default gen_random_uuid(),
  code             text not null unique,
  full_name        text not null,
  job_title        text,
  department       text,
  employment_type  text,
  phone            text,
  phone2           text,
  start_date       date,
  status           text not null default 'active' check (status in ('active', 'inactive')),
  id_document_path text,
  notes            text,
  craft_stages     text[] not null default '{}',
  created_by       uuid,
  created_at       timestamptz not null default now(),
  updated_by       uuid,
  updated_at       timestamptz not null default now()
);

create index if not exists employees_name_trgm_idx on public.employees using gin (full_name gin_trgm_ops);
create index if not exists employees_phone_idx on public.employees (phone);

create or replace trigger employees_touch
  before update on public.employees
  for each row execute function public.fn_touch();

-- -----------------------------------------------------------------------------
-- Items. Categories are the closed set the reference uses.
-- `min_quantity` drives the low-stock badge; null means "no alert".
-- -----------------------------------------------------------------------------
create table if not exists public.items (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique,
  name         text not null,
  category     text not null default 'other'
                 check (category in ('fabric', 'thread', 'button', 'zipper', 'lining',
                                     'packaging', 'spare_part', 'other')),
  base_unit    text not null default 'قطعة',
  default_cost numeric(14,2),
  min_quantity numeric(14,3),
  is_active    boolean not null default true,
  created_by   uuid,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create index if not exists items_name_trgm_idx on public.items using gin (name gin_trgm_ops);

create or replace trigger items_touch
  before update on public.items
  for each row execute function public.fn_touch();

-- -----------------------------------------------------------------------------
-- Warehouses. Needed to model ownership: customer fabric lives in one
-- warehouse, factory consumables in another, finished goods in a third.
-- -----------------------------------------------------------------------------
create table if not exists public.warehouses (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  kind       text not null default 'factory_consumables'
               check (kind in ('customer_fabric', 'factory_consumables', 'finished_goods')),
  is_active  boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- Machines. `kind` is free text (سنجر, أوفر, ...), `location` free text.
-- -----------------------------------------------------------------------------
create table if not exists public.machines (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name       text not null,
  kind       text,
  location   text,
  notes      text,
  is_active  boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace trigger machines_touch
  before update on public.machines
  for each row execute function public.fn_touch();

-- Maintenance log feeds v_machine_summary.
create table if not exists public.machine_maintenance (
  id           uuid primary key default gen_random_uuid(),
  machine_id   uuid not null references public.machines (id) on delete cascade,
  maintenance_date date not null default current_date,
  cost         numeric(14,2) not null default 0,
  description  text,
  account_id   uuid,
  created_by   uuid,
  created_at   timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- Expense categories. `is_overhead` marks factory-wide costs that get spread
-- over production rather than charged to a single order.
-- -----------------------------------------------------------------------------
create table if not exists public.expense_categories (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  name_ar     text not null,
  is_overhead boolean not null default true,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- Reject reasons, used when the foreman records rejected pieces.
-- -----------------------------------------------------------------------------
create table if not exists public.reject_reasons (
  code       text primary key,
  name_ar    text not null,
  is_active  boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- Workflow templates: a named ordered list of stages with a per-piece rate.
-- `depends_on` lets a stage wait for others; the client renders it read-only.
-- -----------------------------------------------------------------------------
create table if not exists public.workflow_templates (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique,
  name_ar    text not null,
  is_default boolean not null default false,
  is_active  boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.workflow_template_stages (
  template_id uuid not null references public.workflow_templates (id) on delete cascade,
  seq         integer not null,
  stage_code  text not null,
  name_ar     text not null,
  rate        numeric(14,2) not null default 0,
  depends_on  text[] not null default '{}',
  primary key (template_id, stage_code)
);

-- Only one template may be the default.
create unique index if not exists workflow_templates_one_default
  on public.workflow_templates ((true)) where is_default;
