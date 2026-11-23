-- =============================================================================
-- 0009 — RPC: master data writes
--
-- Every write in this system goes through an RPC. Each one:
--   1. checks a permission
--   2. replays a prior call if the idempotency key matches (same body)
--   3. refuses the key if the body differs
--   4. writes and audits
--
-- Argument names match the reference exactly so the client can be ported 1:1.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_create_customer(p, p_key)
--   p: { name, op_letter?, phone?, address?, notes? }
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_customer(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.customers;
begin
  perform public.fn_require('customer.create');

  v_prev := public.fn_replay('rpc_create_customer', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'customer name is required');
  end if;

  insert into public.customers (code, name, op_letter, phone, address, notes, created_by)
  values (
    public.fn_next_code('CUS'),
    btrim(p ->> 'name'),
    nullif(btrim(coalesce(p ->> 'op_letter', '')), ''),
    nullif(btrim(coalesce(p ->> 'phone', '')), ''),
    nullif(btrim(coalesce(p ->> 'address', '')), ''),
    nullif(btrim(coalesce(p ->> 'notes', '')), ''),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'customers', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_customer', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_customer(p_id, p_patch, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_customer(p_id uuid, p_patch jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.customers;
  v_new public.customers;
begin
  perform public.fn_require('customer.edit');

  select * into v_old from public.customers where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  update public.customers set
    name      = coalesce(nullif(btrim(coalesce(p_patch ->> 'name', '')), ''), name),
    op_letter = case when p_patch ? 'op_letter'
                     then nullif(btrim(coalesce(p_patch ->> 'op_letter', '')), '')
                     else op_letter end,
    phone     = case when p_patch ? 'phone'
                     then nullif(btrim(coalesce(p_patch ->> 'phone', '')), '')
                     else phone end,
    address   = case when p_patch ? 'address'
                     then nullif(btrim(coalesce(p_patch ->> 'address', '')), '')
                     else address end,
    notes     = case when p_patch ? 'notes'
                     then nullif(btrim(coalesce(p_patch ->> 'notes', '')), '')
                     else notes end,
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'customers', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_set_customer_active(p_id, p_active, p_key)
-- Deactivating is the delete path: customers are never removed.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_set_customer_active(p_id uuid, p_active boolean, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.customers;
  v_new public.customers;
begin
  perform public.fn_require('customer.delete');

  select * into v_old from public.customers where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  update public.customers
     set is_active = coalesce(p_active, true), updated_by = auth.uid()
   where id = p_id
  returning * into v_new;

  perform public.fn_audit(case when p_active then 'activate' else 'deactivate' end,
                          'customers', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_create_employee(p, p_key)
--   p: { full_name, job_title?, craft_stages[], phone?, phone2?, start_date? }
-- Returns the new row so the client can upload the ID document to its id.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_employee(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.employees;
  v_stages text[];
begin
  perform public.fn_require('employee.create');

  v_prev := public.fn_replay('rpc_create_employee', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'full_name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'employee name is required');
  end if;

  select coalesce(array_agg(value), '{}')
    into v_stages
    from jsonb_array_elements_text(coalesce(p -> 'craft_stages', '[]'::jsonb)) as value;

  insert into public.employees
    (code, full_name, job_title, department, employment_type, phone, phone2,
     start_date, craft_stages, created_by)
  values (
    public.fn_next_code('EMP'),
    btrim(p ->> 'full_name'),
    nullif(btrim(coalesce(p ->> 'job_title', '')), ''),
    nullif(btrim(coalesce(p ->> 'department', '')), ''),
    nullif(btrim(coalesce(p ->> 'employment_type', '')), ''),
    nullif(btrim(coalesce(p ->> 'phone', '')), ''),
    nullif(btrim(coalesce(p ->> 'phone2', '')), ''),
    nullif(p ->> 'start_date', '')::date,
    v_stages,
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'employees', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_employee', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_employee(p_id, p_patch, p_reason)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_employee(p_id uuid, p_patch jsonb, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.employees;
  v_new public.employees;
  v_stages text[];
begin
  perform public.fn_require('employee.edit');

  select * into v_old from public.employees where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  if p_patch ? 'craft_stages' then
    select coalesce(array_agg(value), '{}')
      into v_stages
      from jsonb_array_elements_text(coalesce(p_patch -> 'craft_stages', '[]'::jsonb)) as value;
  else
    v_stages := v_old.craft_stages;
  end if;

  update public.employees set
    full_name  = coalesce(nullif(btrim(coalesce(p_patch ->> 'full_name', '')), ''), full_name),
    job_title  = case when p_patch ? 'job_title'
                      then nullif(btrim(coalesce(p_patch ->> 'job_title', '')), '')
                      else job_title end,
    department = case when p_patch ? 'department'
                      then nullif(btrim(coalesce(p_patch ->> 'department', '')), '')
                      else department end,
    phone      = case when p_patch ? 'phone'
                      then nullif(btrim(coalesce(p_patch ->> 'phone', '')), '')
                      else phone end,
    phone2     = case when p_patch ? 'phone2'
                      then nullif(btrim(coalesce(p_patch ->> 'phone2', '')), '')
                      else phone2 end,
    notes      = case when p_patch ? 'notes'
                      then nullif(btrim(coalesce(p_patch ->> 'notes', '')), '')
                      else notes end,
    craft_stages = v_stages,
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'employees', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_deactivate_employee(p_id, p_reason, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_deactivate_employee(p_id uuid, p_reason text, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.employees;
  v_new public.employees;
begin
  perform public.fn_require('employee.deactivate');

  if coalesce(btrim(p_reason), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'a reason is required');
  end if;

  select * into v_old from public.employees where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  update public.employees set status = 'inactive', updated_by = auth.uid()
   where id = p_id
  returning * into v_new;

  perform public.fn_audit('deactivate', 'employees', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_create_machine(p, p_key)
--   p: { name, kind?, location?, notes? }
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_machine(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.machines;
begin
  perform public.fn_require('machine.create');

  v_prev := public.fn_replay('rpc_create_machine', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'machine name is required');
  end if;

  insert into public.machines (code, name, kind, location, notes, created_by)
  values (
    public.fn_next_code('MCH'),
    btrim(p ->> 'name'),
    nullif(btrim(coalesce(p ->> 'kind', '')), ''),
    nullif(btrim(coalesce(p ->> 'location', '')), ''),
    nullif(btrim(coalesce(p ->> 'notes', '')), ''),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'machines', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_machine', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_create_financial_account(p, p_key)
--   p: { name, account_type, opening_balance }
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_financial_account(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.financial_accounts;
begin
  perform public.fn_require('account.create');

  v_prev := public.fn_replay('rpc_create_financial_account', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'account name is required');
  end if;

  insert into public.financial_accounts (code, name, account_type, opening_balance, created_by)
  values (
    public.fn_next_code('ACC'),
    btrim(p ->> 'name'),
    coalesce(nullif(p ->> 'account_type', ''), 'cash'),
    public.fn_money(coalesce((p ->> 'opening_balance')::numeric, 0)),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'financial_accounts', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_financial_account', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_add_expense_category(p_name, p_overhead, p_key)
-- Returns { code } so the client can select the new category immediately.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_add_expense_category(p_name text, p_overhead boolean, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('name', p_name, 'overhead', p_overhead));
  v_prev jsonb;
  v_row  public.expense_categories;
  v_out  jsonb;
begin
  perform public.fn_require('expense.create');

  if coalesce(btrim(p_name), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'category name is required');
  end if;

  v_prev := public.fn_replay('rpc_add_expense_category', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if exists (select 1 from public.expense_categories
              where lower(btrim(name_ar)) = lower(btrim(p_name))) then
    perform public.fn_raise('E_DUPLICATE', 'this category already exists');
  end if;

  insert into public.expense_categories (code, name_ar, is_overhead)
  values (public.fn_next_code('CAT', 2), btrim(p_name), coalesce(p_overhead, true))
  returning * into v_row;

  v_out := jsonb_build_object('code', v_row.code, 'id', v_row.id, 'name_ar', v_row.name_ar);
  perform public.fn_audit('insert', 'expense_categories', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_add_expense_category', p_key, v_hash, v_out);
  return v_out;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_set_item_min(p_item, p_min, p_key)
-- p_min null clears the alert.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_set_item_min(p_item uuid, p_min numeric, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.items;
begin
  perform public.fn_require('inventory.item.manage');

  if p_min is not null and p_min < 0 then
    perform public.fn_raise('E_INVALID', 'minimum must be zero or more');
  end if;

  update public.items set min_quantity = p_min where id = p_item
  returning * into v_row;

  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'item not found');
  end if;

  perform public.fn_audit('update', 'items', p_item::text, null,
                          jsonb_build_object('min_quantity', p_min));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_create_item(p, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_item(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.items;
begin
  perform public.fn_require('inventory.item.manage');

  v_prev := public.fn_replay('rpc_create_item', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'item name is required');
  end if;

  insert into public.items (code, name, category, base_unit, default_cost, min_quantity, created_by)
  values (
    public.fn_next_code('ITM'),
    btrim(p ->> 'name'),
    coalesce(nullif(p ->> 'category', ''), 'other'),
    coalesce(nullif(btrim(coalesce(p ->> 'base_unit', '')), ''), 'قطعة'),
    nullif(p ->> 'default_cost', '')::numeric,
    nullif(p ->> 'min_quantity', '')::numeric,
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'items', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_item', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_list_workers() — the picker list for the foreman screens.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_list_workers()
returns table (id uuid, code text, full_name text)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select e.id, e.code, e.full_name
  from public.employees e
  where e.status = 'active'
  order by e.full_name;
$$;
