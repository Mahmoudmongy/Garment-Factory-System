-- =============================================================================
-- 0010 — RPC: finance
--
-- The ledger rule: money never moves by updating a row. Every movement is an
-- insert, and undoing one is another insert that points back at the original
-- through reverses_id. v_account_balances sums them.
--
-- Payment methods are derived from the account type, exactly as the reference
-- does it: a bank account can only be paid by cheque or transfer, a cash
-- account only in cash, anything else by any of the three.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Shared guard: a movement must not push an account below zero unless the
-- account allows it.
-- -----------------------------------------------------------------------------
create or replace function public.fn_assert_funds(p_account uuid, p_delta numeric)
returns void
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_allowed boolean;
  v_balance numeric;
begin
  select allow_negative into v_allowed from public.financial_accounts where id = p_account;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'account not found');
  end if;

  if v_allowed then
    return;
  end if;

  select coalesce(a.opening_balance, 0)
       + coalesce(sum(case when t.direction = 'in' then t.amount else -t.amount end), 0)
    into v_balance
    from public.financial_accounts a
    left join public.financial_transactions t on t.account_id = a.id
   where a.id = p_account
   group by a.id, a.opening_balance;

  if v_balance + p_delta < 0 then
    perform public.fn_raise('E_INSUFFICIENT_FUNDS', 'the account balance is not enough');
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_post_manual_transaction(p_account, p_direction, p_amount, p_date,
--                             p_description, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_post_manual_transaction(
  p_account     uuid,
  p_direction   text,
  p_amount      numeric,
  p_date        date,
  p_description text,
  p_key         text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash  text := public.fn_request_hash(jsonb_build_object(
                    'account', p_account, 'direction', p_direction,
                    'amount', p_amount, 'date', p_date, 'description', p_description));
  v_prev  jsonb;
  v_row   public.financial_transactions;
begin
  perform public.fn_require('account.transaction.create');

  v_prev := public.fn_replay('rpc_post_manual_transaction', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_direction not in ('in', 'out') then
    perform public.fn_raise('E_INVALID', 'direction must be in or out');
  end if;
  if coalesce(p_amount, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'date is required');
  end if;
  if length(btrim(coalesce(p_description, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'description needs at least 3 characters');
  end if;

  if p_direction = 'out' then
    perform public.fn_assert_funds(p_account, -p_amount);
  end if;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, idempotency_key, request_hash, created_by)
  values
    (p_account, p_date, p_direction, public.fn_money(p_amount), btrim(p_description),
     'manual', p_key, v_hash, auth.uid())
  returning * into v_row;

  perform public.fn_audit('insert', 'financial_transactions', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_post_manual_transaction', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_transfer_funds(p_from, p_to, p_amount, p_date, p_description, p_key)
--
-- A transfer is two rows sharing a transfer_group_id. Both are inserted, so the
-- pair can never be half-applied.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_transfer_funds(
  p_from        uuid,
  p_to          uuid,
  p_amount      numeric,
  p_date        date,
  p_description text,
  p_key         text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash  text := public.fn_request_hash(jsonb_build_object(
                    'from', p_from, 'to', p_to, 'amount', p_amount, 'date', p_date));
  v_group uuid := gen_random_uuid();
  v_out   public.financial_transactions;
  v_in    public.financial_transactions;
  v_desc  text;
  v_name_from text;
  v_name_to   text;
  v_prev  jsonb;
  v_result jsonb;
begin
  perform public.fn_require('account.transaction.create');

  if p_from = p_to then
    perform public.fn_raise('E_INVALID', 'pick two different accounts');
  end if;
  if coalesce(p_amount, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if p_date is null then
    perform public.fn_raise('E_REQUIRED', 'date is required');
  end if;

  v_prev := public.fn_replay('rpc_transfer_funds', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  perform public.fn_assert_funds(p_from, -p_amount);

  select name into v_name_from from public.financial_accounts where id = p_from;
  select name into v_name_to   from public.financial_accounts where id = p_to;
  v_desc := coalesce(nullif(btrim(coalesce(p_description, '')), ''),
                     'تحويل من ' || coalesce(v_name_from, '') || ' إلى ' || coalesce(v_name_to, ''));

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, transfer_group_id, idempotency_key, request_hash, created_by)
  values
    (p_from, p_date, 'out', public.fn_money(p_amount), v_desc,
     'transfer', v_group, p_key, v_hash, auth.uid())
  returning * into v_out;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, transfer_group_id, created_by)
  values
    (p_to, p_date, 'in', public.fn_money(p_amount), v_desc,
     'transfer', v_group, auth.uid())
  returning * into v_in;

  v_result := jsonb_build_object('transfer_group_id', v_group,
                                 'out_id', v_out.id, 'in_id', v_in.id);
  perform public.fn_audit('insert', 'financial_transactions', v_out.id::text, null,
                          jsonb_build_object('transfer_group_id', v_group, 'amount', p_amount));
  perform public.fn_remember('rpc_transfer_funds', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_reverse_financial_transaction(p_id, p_reason, p_key)
--
-- Inserts the mirror row. The original is left untouched so the audit trail
-- still shows what happened.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_reverse_financial_transaction(
  p_id     uuid,
  p_reason text,
  p_key    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_orig public.financial_transactions;
  v_row  public.financial_transactions;
begin
  perform public.fn_require('account.transaction.reverse');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_orig from public.financial_transactions where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'transaction not found');
  end if;

  if exists (select 1 from public.financial_transactions where reverses_id = p_id) then
    perform public.fn_raise('E_ALREADY_REVERSED', 'this transaction was already reversed');
  end if;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, reverses_id, idempotency_key, created_by)
  values
    (v_orig.account_id, current_date,
     case when v_orig.direction = 'in' then 'out' else 'in' end,
     v_orig.amount,
     'عكس: ' || coalesce(v_orig.description, ''),
     'reversal', p_id, p_id, p_key, auth.uid())
  returning * into v_row;

  perform public.fn_audit('reverse', 'financial_transactions', p_id::text,
                          to_jsonb(v_orig), to_jsonb(v_row), p_reason);
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_void_transfer(p_transfer, p_reason, p_key)
-- Cancels both legs of a transfer at once.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_void_transfer(
  p_transfer uuid,
  p_reason   text,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_leg public.financial_transactions;
  v_row public.financial_transactions;
  v_n   integer := 0;
begin
  perform public.fn_require('account.transaction.reverse');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  if not exists (select 1 from public.financial_transactions
                  where transfer_group_id = p_transfer and source_type = 'transfer') then
    perform public.fn_raise('E_NOT_FOUND', 'transfer not found');
  end if;

  if exists (select 1 from public.financial_transactions
              where transfer_group_id = p_transfer and source_type = 'reversal') then
    perform public.fn_raise('E_ALREADY_REVERSED', 'this transfer was already cancelled');
  end if;

  for v_leg in
    select * from public.financial_transactions
     where transfer_group_id = p_transfer and source_type = 'transfer'
  loop
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, reverses_id, created_by)
    values
      (v_leg.account_id, current_date,
       case when v_leg.direction = 'in' then 'out' else 'in' end,
       v_leg.amount,
       'إلغاء تحويل: ' || coalesce(v_leg.description, ''),
       'reversal', v_leg.id, v_leg.id, auth.uid())
    returning * into v_row;
    v_n := v_n + 1;
  end loop;

  perform public.fn_audit('void_transfer', 'financial_transactions', p_transfer::text,
                          null, jsonb_build_object('legs', v_n), p_reason);
  return jsonb_build_object('legs', v_n);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_record_expense(p, p_key)
--   p: { category, account, amount, date, description,
--        order?, machine?, payment{method,reference,due_date} }
-- -----------------------------------------------------------------------------
create or replace function public.rpc_record_expense(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(p);
  v_prev   jsonb;
  v_row    public.expenses;
  v_amount numeric := public.fn_money(coalesce((p ->> 'amount')::numeric, 0));
  v_acct   uuid := nullif(p ->> 'account', '')::uuid;
  v_cat    uuid := nullif(p ->> 'category', '')::uuid;
  v_date   date := nullif(p ->> 'date', '')::date;
  v_desc   text := btrim(coalesce(p ->> 'description', ''));
  v_pay    jsonb := coalesce(p -> 'payment', '{}'::jsonb);
  v_method text := nullif(v_pay ->> 'method', '');
  v_txn    public.financial_transactions;
begin
  perform public.fn_require('expense.create');

  v_prev := public.fn_replay('rpc_record_expense', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_cat is null then
    perform public.fn_raise('E_REQUIRED', 'pick a category');
  end if;
  if v_acct is null then
    perform public.fn_raise('E_REQUIRED', 'pick the paying account');
  end if;
  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if v_date is null then
    perform public.fn_raise('E_REQUIRED', 'pick a date');
  end if;
  if length(v_desc) < 3 then
    perform public.fn_raise('E_REQUIRED', 'description needs at least 3 characters');
  end if;

  perform public.fn_assert_funds(v_acct, -v_amount);

  insert into public.expenses
    (code, category_id, account_id, amount, expense_date, description,
     production_order_id, machine_id, method_code, reference_no, cheque_due_date,
     idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('EXP'),
     v_cat, v_acct, v_amount, v_date, v_desc,
     nullif(p ->> 'order', '')::uuid,
     nullif(p ->> 'machine', '')::uuid,
     v_method,
     case when v_method = 'cash' then null else nullif(btrim(coalesce(v_pay ->> 'reference', '')), '') end,
     case when v_method = 'cheque' then nullif(v_pay ->> 'due_date', '')::date else null end,
     p_key, v_hash, auth.uid())
  returning * into v_row;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     method_code, reference_no, cheque_due_date, source_type, source_id, created_by)
  values
    (v_acct, v_date, 'out', v_amount, v_desc,
     v_method,
     case when v_method = 'cash' then null else nullif(btrim(coalesce(v_pay ->> 'reference', '')), '') end,
     case when v_method = 'cheque' then nullif(v_pay ->> 'due_date', '')::date else null end,
     'expense', v_row.id, auth.uid())
  returning * into v_txn;

  perform public.fn_audit('insert', 'expenses', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_record_expense', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_void_expense(p_id, p_reason, p_key)
-- Voids the expense and reverses its money movement.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_void_expense(p_id uuid, p_reason text, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.expenses;
  v_new public.expenses;
  v_txn public.financial_transactions;
begin
  perform public.fn_require('expense.reverse');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.expenses where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'expense not found');
  end if;
  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this expense is already void');
  end if;

  update public.expenses set status = 'void', void_reason = btrim(p_reason)
   where id = p_id
  returning * into v_new;

  select * into v_txn from public.financial_transactions
   where source_type = 'expense' and source_id = p_id and reverses_id is null
   limit 1;

  if found then
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, reverses_id, created_by)
    values
      (v_txn.account_id, current_date,
       case when v_txn.direction = 'in' then 'out' else 'in' end,
       v_txn.amount, 'إلغاء مصروف: ' || coalesce(v_txn.description, ''),
       'reversal', v_txn.id, v_txn.id, auth.uid());
  end if;

  perform public.fn_audit('void', 'expenses', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;
