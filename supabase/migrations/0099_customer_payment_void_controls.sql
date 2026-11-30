-- ============================================================================
-- 0099 — Protect cash balances when reversing incoming customer/manual receipts.
--
-- A receipt reversal is an outgoing cash movement. It must use the same
-- serialized available-funds guard as every other withdrawal, and it must not
-- void a source document unless its original cash movement exists exactly once.
-- ============================================================================
begin;

create or replace function public.rpc_void_payment(
  p_id uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id', p_id, 'reason', p_reason));
  v_prev jsonb;
  v_customer uuid;
  v_old public.customer_payments;
  v_new public.customer_payments;
  v_txn public.financial_transactions;
  v_reversal public.financial_transactions;
  v_txn_count integer;
  v_result jsonb;
begin
  perform public.fn_require('customer.payment.void');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select customer_id into v_customer
    from public.customer_payments
   where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'payment not found');
  end if;

  -- Match the customer-first lock order used by receipt creation/allocation.
  perform 1 from public.customers where id = v_customer for update;

  select * into v_old
    from public.customer_payments
   where id = p_id
   for update;

  v_prev := public.fn_replay('rpc_void_payment', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this payment is already void');
  end if;

  select count(*)::integer into v_txn_count
    from public.financial_transactions
   where source_type = 'customer_payment'
     and source_id = p_id
     and reverses_id is null;

  if v_txn_count <> 1 then
    perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
      'the original cash movement for this customer payment is missing or duplicated');
  end if;

  select * into v_txn
    from public.financial_transactions
   where source_type = 'customer_payment'
     and source_id = p_id
     and reverses_id is null
   for update;

  if v_txn.direction <> 'in'
     or v_txn.account_id is distinct from v_old.account_id
     or v_txn.amount is distinct from v_old.amount then
    perform public.fn_raise('E_INVALID_FINANCIAL_TRANSACTION',
      'the original cash movement does not match the customer payment');
  end if;

  if exists (
    select 1 from public.financial_transactions
     where reverses_id = v_txn.id
  ) then
    perform public.fn_raise('E_ALREADY_REVERSED',
      'the original customer receipt was already reversed');
  end if;

  -- Reversing a receipt takes money OUT. Lock the account and re-read its
  -- committed balance before changing either ledger.
  perform public.fn_assert_funds(v_txn.account_id, -v_txn.amount);

  update public.customer_payments
     set status = 'void',
         void_reason = btrim(p_reason)
   where id = p_id
   returning * into v_new;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, reverses_id, idempotency_key, created_by)
  values
    (v_txn.account_id, current_date, 'out', v_txn.amount,
     'إلغاء تحصيل: ' || coalesce(v_txn.description, ''),
     'reversal', v_txn.id, v_txn.id,
     case when p_key is null then null else p_key || ':reverse' end,
     auth.uid())
  returning * into v_reversal;

  perform public.fn_audit('void', 'customer_payments', p_id::text,
    to_jsonb(v_old), to_jsonb(v_new) || jsonb_build_object('reversal', to_jsonb(v_reversal)),
    p_reason);

  v_result := to_jsonb(v_new);
  perform public.fn_remember('rpc_void_payment', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- Generic cash-only reversals are limited to unlinked manual entries. If the
-- original entry was an inflow, its reversal is a withdrawal and must be
-- blocked when the account no longer has enough funds.
create or replace function public.rpc_reverse_financial_transaction(
  p_id uuid,
  p_reason text,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id', p_id, 'reason', p_reason));
  v_prev jsonb;
  v_orig public.financial_transactions;
  v_row public.financial_transactions;
begin
  perform public.fn_require('account.transaction.reverse');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  v_prev := public.fn_replay('rpc_reverse_financial_transaction', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_orig
    from public.financial_transactions
   where id = p_id
   for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'transaction not found');
  end if;

  if v_orig.source_type is distinct from 'manual'
     or v_orig.source_id is not null
     or v_orig.reverses_id is not null then
    perform public.fn_raise('E_SOURCE_LINKED',
      'this movement belongs to a source document; void that document instead');
  end if;

  if exists (
    select 1 from public.financial_transactions where reverses_id = p_id
  ) then
    perform public.fn_raise('E_ALREADY_REVERSED',
      'this transaction was already reversed');
  end if;

  if v_orig.direction = 'in' then
    perform public.fn_assert_funds(v_orig.account_id, -v_orig.amount);
  end if;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, reverses_id, idempotency_key, created_by)
  values
    (v_orig.account_id, current_date,
     case when v_orig.direction = 'in' then 'out' else 'in' end,
     v_orig.amount, 'عكس: ' || coalesce(v_orig.description, ''),
     'reversal', p_id, p_id,
     case when p_key is null then null else p_key || ':reverse' end,
     auth.uid())
  returning * into v_row;

  perform public.fn_audit('reverse', 'financial_transactions', p_id::text,
    to_jsonb(v_orig), to_jsonb(v_row), p_reason);

  v_prev := to_jsonb(v_row);
  perform public.fn_remember('rpc_reverse_financial_transaction', p_key, v_hash, v_prev);
  return v_prev;
end;
$$;

commit;
