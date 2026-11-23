-- =============================================================================
-- 0017 — RPC: workflow templates, payroll, fabric returns
--
-- Templates are the reusable stage plans. An order copies one at creation and
-- then keeps its own editable copy, so editing a template never rewrites
-- history on orders already in production.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_create_workflow_template(p_name, p_copy_from, p_key)
-- Copying an existing template seeds the new one with its stages.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_workflow_template(
  p_name      text,
  p_copy_from uuid default null,
  p_key       text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.workflow_templates;
begin
  perform public.fn_require('production.order.create');

  if coalesce(btrim(p_name), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'write a template name');
  end if;

  if exists (select 1 from public.workflow_templates
              where lower(btrim(name_ar)) = lower(btrim(p_name))) then
    perform public.fn_raise('E_DUPLICATE', 'a template with this name already exists');
  end if;

  insert into public.workflow_templates (code, name_ar)
  values (public.fn_next_code('WFT', 3), btrim(p_name))
  returning * into v_row;

  if p_copy_from is not null then
    insert into public.workflow_template_stages
      (template_id, seq, stage_code, name_ar, rate, depends_on)
    select v_row.id, seq, stage_code, name_ar, rate, depends_on
      from public.workflow_template_stages
     where template_id = p_copy_from;
  end if;

  perform public.fn_audit('insert', 'workflow_templates', v_row.id::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_rename_workflow_template(p_template, p_name, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_rename_workflow_template(
  p_template uuid,
  p_name     text,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.workflow_templates;
begin
  perform public.fn_require('production.order.create');

  if coalesce(btrim(p_name), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'write a template name');
  end if;

  update public.workflow_templates set name_ar = btrim(p_name)
   where id = p_template
  returning * into v_row;

  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'template not found');
  end if;

  perform public.fn_audit('update', 'workflow_templates', p_template::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_set_template_stages(p_template, p_stages, p_key)
-- Replaces the whole stage list. Stages already used by a live order are not
-- touched there — orders hold their own copy.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_set_template_stages(
  p_template uuid,
  p_stages   jsonb,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_stage jsonb;
  v_seq   integer := 0;
  v_codes text[] := '{}';
  v_count integer := 0;
begin
  perform public.fn_require('production.order.create');

  if not exists (select 1 from public.workflow_templates where id = p_template) then
    perform public.fn_raise('E_NOT_FOUND', 'template not found');
  end if;
  if jsonb_array_length(coalesce(p_stages, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one stage');
  end if;

  -- validate everything before deleting anything
  for v_stage in select * from jsonb_array_elements(p_stages)
  loop
    v_seq := v_seq + 1;
    if coalesce(btrim(v_stage ->> 'stage_code'), '') = '' then
      perform public.fn_raise('E_REQUIRED', 'every stage needs a code');
    end if;
    if coalesce(btrim(v_stage ->> 'name_ar'), '') = '' then
      perform public.fn_raise('E_REQUIRED', 'every stage needs a name');
    end if;
    if coalesce((v_stage ->> 'rate')::numeric, 0) < 0 then
      perform public.fn_raise('E_INVALID', 'a rate cannot be negative');
    end if;
    if (v_stage ->> 'stage_code') = any (v_codes) then
      perform public.fn_raise('E_DUPLICATE', 'the same stage code appears twice');
    end if;
    v_codes := array_append(v_codes, v_stage ->> 'stage_code');
  end loop;

  delete from public.workflow_template_stages where template_id = p_template;

  v_seq := 0;
  for v_stage in select * from jsonb_array_elements(p_stages)
  loop
    v_seq := v_seq + 1;
    insert into public.workflow_template_stages
      (template_id, seq, stage_code, name_ar, rate, depends_on)
    values (
      p_template, v_seq,
      v_stage ->> 'stage_code',
      btrim(v_stage ->> 'name_ar'),
      public.fn_money(coalesce((v_stage ->> 'rate')::numeric, 0)),
      coalesce(
        (select array_agg(value)
           from jsonb_array_elements_text(coalesce(v_stage -> 'depends_on', '[]'::jsonb)) as value),
        '{}'::text[]));
    v_count := v_count + 1;
  end loop;

  perform public.fn_audit('set_stages', 'workflow_templates', p_template::text, null,
                          jsonb_build_object('stages', v_count));
  return jsonb_build_object('template_id', p_template, 'stages', v_count);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_set_default_workflow_template(p_template)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_set_default_workflow_template(p_template uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  perform public.fn_require('production.order.create');

  if not exists (select 1 from public.workflow_templates where id = p_template and is_active) then
    perform public.fn_raise('E_NOT_FOUND', 'template not found');
  end if;

  update public.workflow_templates set is_default = false where is_default and id <> p_template;
  update public.workflow_templates set is_default = true where id = p_template;

  perform public.fn_audit('set_default', 'workflow_templates', p_template::text);
  return jsonb_build_object('template_id', p_template);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_deactivate_workflow_template(p_template, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_deactivate_workflow_template(
  p_template uuid,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.workflow_templates;
begin
  perform public.fn_require('production.order.create');

  if exists (select 1 from public.production_orders
              where template_id = p_template and status = 'open') then
    perform public.fn_raise('E_HAS_OPEN_WORK', 'open orders still use this template');
  end if;

  update public.workflow_templates
     set is_active = false, is_default = false
   where id = p_template
  returning * into v_row;

  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'template not found');
  end if;

  perform public.fn_audit('deactivate', 'workflow_templates', p_template::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_post_monthly_salaries(p_month)
--
-- For a given month, pay every active employee what they earned and have not
-- been paid yet. p_month is the first day of the month (the client sends
-- `YYYY-MM-01`). Money leaves the first active cash account.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_post_monthly_salaries(p_month date)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_from    date := date_trunc('month', p_month)::date;
  v_to      date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_account uuid;
  v_emp     record;
  v_earned  numeric;
  v_paid    numeric;
  v_due     numeric;
  v_count   integer := 0;
  v_total   numeric := 0;
  v_row     public.worker_payments;
begin
  perform public.fn_require('worker.payment.create');

  if p_month is null then
    perform public.fn_raise('E_REQUIRED', 'pick a month');
  end if;
  if v_to > current_date then
    perform public.fn_raise('E_INVALID', 'this month has not finished yet');
  end if;

  select id into v_account from public.financial_accounts
   where is_active and account_type = 'cash' order by created_at limit 1;
  if v_account is null then
    perform public.fn_raise('E_NOT_FOUND', 'there is no cash account to pay from');
  end if;

  for v_emp in select id, full_name from public.employees where status = 'active'
  loop
    select coalesce(sum(wr.amount), 0) into v_earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = v_emp.id
       and wr.receipt_date between v_from and v_to;

    select coalesce(sum(amount), 0) into v_paid
      from public.worker_payments
     where employee_id = v_emp.id
       and period_from = v_from
       and period_to = v_to;

    v_due := public.fn_money(v_earned - v_paid);

    if v_due > 0 then
      perform public.fn_assert_funds(v_account, -v_due);

      insert into public.worker_payments
        (code, employee_id, account_id, amount, period_from, period_to,
         payment_date, notes, created_by)
      values
        (public.fn_next_code('PAY'), v_emp.id, v_account, v_due, v_from, v_to,
         current_date, 'راتب شهر ' || to_char(v_from, 'YYYY-MM'), auth.uid())
      returning * into v_row;

      insert into public.financial_transactions
        (account_id, transaction_date, direction, amount, description,
         source_type, source_id, created_by)
      values
        (v_account, current_date, 'out', v_due,
         'راتب ' || v_emp.full_name || ' — ' || to_char(v_from, 'YYYY-MM'),
         'salary', v_row.id, auth.uid());

      v_count := v_count + 1;
      v_total := v_total + v_due;
    end if;
  end loop;

  perform public.fn_audit('post_salaries', 'worker_payments', to_char(v_from, 'YYYY-MM'), null,
                          jsonb_build_object('employees', v_count, 'total', v_total));
  return jsonb_build_object('month', to_char(v_from, 'YYYY-MM'),
                            'employees', v_count,
                            'total', public.fn_money(v_total));
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_return_customer_fabric(p_customer, p_date, p_lines, p_notes, p_key)
-- The customer takes back unused fabric. Stock leaves the customer balance.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_return_customer_fabric(
  p_customer uuid,
  p_date     date,
  p_lines    jsonb,
  p_notes    text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_move  public.fabric_movements;
  v_wh    uuid := public.fn_warehouse_for('customer_fabric');
  v_line  jsonb;
  v_item  public.items;
  v_qty   numeric;
  v_avail numeric;
  v_used  jsonb := '{}'::jsonb;
  v_count integer := 0;
  v_item_id uuid;
begin
  perform public.fn_require('inventory.return');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'pick a date');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, created_by)
  values
    ('return', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''), p_key, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    /* The warehouse screen sends a colour, not an item id. */
    if nullif(v_line ->> 'item_id', '') is null
       and coalesce(btrim(v_line ->> 'color'), '') <> '' then
      select id into v_item_id from public.items
       where lower(btrim(name)) = lower(btrim(v_line ->> 'color')) limit 1;
      if v_item_id is null then
        perform public.fn_raise('E_NOT_FOUND',
          'the customer has no fabric in ' || (v_line ->> 'color'));
      end if;
      v_line := v_line || jsonb_build_object('item_id', v_item_id);
    end if;

    if nullif(v_line ->> 'item_id', '') is null then
      perform public.fn_raise('E_REQUIRED', 'pick an item on every line');
    end if;

    select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;

    v_avail := public.fn_on_hand(v_item.id, 'customer', p_customer)
               - coalesce((v_used ->> v_item.id::text)::numeric, 0);
    if v_qty > v_avail + 1e-9 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'the customer does not have that much ' || v_item.name);
    end if;
    v_used := jsonb_set(v_used, array[v_item.id::text],
                        to_jsonb(coalesce((v_used ->> v_item.id::text)::numeric, 0) + v_qty));

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       ownership, customer_id, source_type, source_id, created_by)
    values
      (p_date, 'return', 'out', v_item.id, v_wh, v_qty, v_item.base_unit,
       'customer', p_customer, 'customer_return', v_move.id, auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters)
    values (v_move.id, v_item.id, v_qty);

    v_count := v_count + 1;
  end loop;

  perform public.fn_audit('return', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', v_count));
  return jsonb_build_object('id', v_move.id, 'lines', v_count);
end;
$$;
