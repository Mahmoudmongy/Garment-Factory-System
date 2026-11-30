-- ============================================================================
-- 0097 — Atomic, idempotent void paths for supplier payments, purchases,
-- expenses and account transfers.
-- ============================================================================
begin;

-- Serialize supplier payments and voids on the supplier ledger row.
create or replace function public.rpc_pay_supplier(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(p);
  v_prev   jsonb;
  v_row    public.supplier_payments;
  v_sup    public.suppliers;
  v_amount numeric := public.fn_money(coalesce((p ->> 'amount')::numeric, 0));
  v_date   date := coalesce(nullif(p ->> 'date', '')::date, current_date);
  v_account uuid := nullif(p ->> 'account', '')::uuid;
  v_method text := nullif(p ->> 'method', '');
begin
  perform public.fn_require('supplier.payment.create');

  -- Lock the supplier before replay lookup so identical concurrent requests
  -- serialize on the same ledger owner.
  select * into v_sup from public.suppliers
   where id = (p ->> 'supplier')::uuid
   for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'supplier not found');
  end if;

  v_prev := public.fn_replay('rpc_pay_supplier', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'the amount must be greater than zero');
  end if;
  if v_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the paying account');
  end if;

  perform public.fn_assert_funds(v_account, -v_amount);

  insert into public.supplier_payments
    (code, supplier_id, account_id, payment_date, amount, method_code,
     reference_no, notes, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('SPY'), v_sup.id, v_account, v_date, v_amount, v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p ->> 'reference', '')), '') end,
     nullif(btrim(coalesce(p ->> 'notes', '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_row;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description, method_code,
     reference_no, source_type, source_id, created_by)
  values
    (v_account, v_date, 'out', v_amount,
     'سداد للمورد ' || v_sup.name || ' — ' || v_row.code,
     v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p ->> 'reference', '')), '') end,
     'supplier_payment', v_row.id, auth.uid());

  perform public.fn_audit('insert', 'supplier_payments', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_pay_supplier', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

create or replace function public.rpc_void_supplier_payment(
  p_id uuid, p_reason text, p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id',p_id,'reason',p_reason));
  v_prev jsonb;
  v_supplier uuid;
  v_old public.supplier_payments;
  v_new public.supplier_payments;
  v_txn public.financial_transactions;
  v_rev public.financial_transactions;
  v_result jsonb;
  v_count integer := 0;
begin
  perform public.fn_require('supplier.payment.void');
  if length(btrim(coalesce(p_reason,''))) < 3 then
    perform public.fn_raise('E_REQUIRED','a reason of at least 3 characters is required');
  end if;

  select supplier_id into v_supplier from public.supplier_payments where id=p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND','payment not found'); end if;
  perform 1 from public.suppliers where id=v_supplier for update;

  v_prev := public.fn_replay('rpc_void_supplier_payment',p_key,v_hash);
  if v_prev is not null then return v_prev; end if;

  select * into v_old from public.supplier_payments where id=p_id for update;
  if v_old.status='void' then
    perform public.fn_raise('E_ALREADY_VOID','this payment is already void');
  end if;

  for v_txn in
    select * from public.financial_transactions
     where source_type='supplier_payment' and source_id=p_id and reverses_id is null
     order by id for update
  loop
    insert into public.financial_transactions
      (account_id,transaction_date,direction,amount,description,
       source_type,source_id,reverses_id,idempotency_key,created_by)
    values
      (v_txn.account_id,current_date,
       case when v_txn.direction='in' then 'out' else 'in' end,
       v_txn.amount,'إلغاء سداد مورد: '||coalesce(v_txn.description,''),
       'reversal',v_txn.id,v_txn.id,
       case when p_key is null then null else p_key||':reverse:'||v_count::text end,
       auth.uid())
    returning * into v_rev;
    v_count:=v_count+1;
  end loop;

  if v_count=0 then
    perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
      'the original cash movement for this supplier payment was not found');
  end if;

  update public.supplier_payments
     set status='void',void_reason=btrim(p_reason)
   where id=p_id returning * into v_new;

  perform public.fn_audit('void','supplier_payments',p_id::text,to_jsonb(v_old),to_jsonb(v_new),p_reason);
  v_result:=to_jsonb(v_new)||jsonb_build_object('reversed_movements',v_count);
  perform public.fn_remember('rpc_void_supplier_payment',p_key,v_hash,v_result);
  return v_result;
end;
$$;

-- A purchase can only be voided while its received stock remains in the
-- original warehouse. This prevents a cancellation from manufacturing
-- negative inventory or removing stock from a different warehouse.
create or replace function public.rpc_void_purchase(
  p_id uuid, p_reason text, p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id',p_id,'reason',p_reason));
  v_prev jsonb;
  v_old public.purchases;
  v_new public.purchases;
  v_inv public.inventory_transactions;
  v_txn public.financial_transactions;
  v_rev public.financial_transactions;
  v_available numeric;
  v_bad boolean;
  v_cash_count integer:=0;
  v_stock_count integer:=0;
  v_result jsonb;
begin
  perform public.fn_require('inventory.reverse');
  if length(btrim(coalesce(p_reason,''))) < 3 then
    perform public.fn_raise('E_REQUIRED','a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.purchases where id=p_id for update;
  if not found then perform public.fn_raise('E_NOT_FOUND','purchase not found'); end if;

  v_prev:=public.fn_replay('rpc_void_purchase',p_key,v_hash);
  if v_prev is not null then return v_prev; end if;
  if v_old.status='void' then
    perform public.fn_raise('E_ALREADY_VOID','this purchase is already void');
  end if;

  -- Ensure the receipt ledger and purchase lines still describe the same stock.
  select exists (
    select 1
      from (select item_id,sum(quantity) as quantity
              from public.purchase_lines where purchase_id=p_id group by item_id) l
      full join (select item_id,sum(quantity) as quantity
                   from public.inventory_transactions
                  where source_type='purchase' and source_id=p_id group by item_id) t
        using (item_id)
     where l.item_id is null or t.item_id is null
        or abs(coalesce(l.quantity,0)-coalesce(t.quantity,0)) > 0.001
  ) into v_bad;
  if v_bad then
    perform public.fn_raise('E_MISSING_INVENTORY_MOVEMENT',
      'purchase lines do not match the original stock receipt movements');
  end if;

  -- Lock stock by item/ownership before checking the exact source warehouse.
  for v_inv in
    select * from public.inventory_transactions
     where source_type='purchase' and source_id=p_id
     order by item_id,warehouse_id,id
     for update
  loop
    if exists (select 1 from public.inventory_transactions where reverses_id=v_inv.id) then
      perform public.fn_raise('E_ALREADY_REVERSED','a stock receipt movement was already reversed');
    end if;

    perform public.fn_lock_stock(v_inv.item_id,v_inv.ownership,v_inv.customer_id);

    select coalesce(sum(case when t.direction='in' then t.quantity else -t.quantity end),0)
      into v_available
      from public.inventory_transactions t
     where t.item_id=v_inv.item_id
       and t.warehouse_id=v_inv.warehouse_id
       and t.ownership=v_inv.ownership
       and t.customer_id is not distinct from v_inv.customer_id;

    if v_available + 0.0001 < v_inv.quantity then
      perform public.fn_raise('E_STOCK_INSUFFICIENT',
        'the purchased quantity is no longer available in its original warehouse');
    end if;

    insert into public.inventory_transactions
      (transaction_date,txn_type,direction,item_id,warehouse_id,quantity,unit,
       unit_cost,ownership,customer_id,source_type,source_id,reverses_id,notes,created_by)
    values
      (current_date,'return','out',v_inv.item_id,v_inv.warehouse_id,v_inv.quantity,v_inv.unit,
       v_inv.unit_cost,v_inv.ownership,v_inv.customer_id,'reversal',p_id,v_inv.id,
       btrim(p_reason),auth.uid());
    v_stock_count:=v_stock_count+1;
  end loop;

  for v_txn in
    select * from public.financial_transactions
     where source_type='purchase' and source_id=p_id and reverses_id is null
     order by id for update
  loop
    insert into public.financial_transactions
      (account_id,transaction_date,direction,amount,description,
       source_type,source_id,reverses_id,idempotency_key,created_by)
    values
      (v_txn.account_id,current_date,
       case when v_txn.direction='in' then 'out' else 'in' end,
       v_txn.amount,'إلغاء مشتريات: '||coalesce(v_txn.description,''),
       'reversal',v_txn.id,v_txn.id,
       case when p_key is null then null else p_key||':cash:'||v_cash_count::text end,
       auth.uid())
    returning * into v_rev;
    v_cash_count:=v_cash_count+1;
  end loop;

  if coalesce(v_old.paid_now,0)>0 and v_cash_count=0 then
    perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
      'the original cash movement for the paid part of this purchase was not found');
  end if;

  update public.purchases set status='void',void_reason=btrim(p_reason)
   where id=p_id returning * into v_new;

  perform public.fn_audit('void','purchases',p_id::text,to_jsonb(v_old),to_jsonb(v_new),p_reason);
  v_result:=to_jsonb(v_new)||jsonb_build_object(
    'reversed_stock_movements',v_stock_count,'reversed_cash_movements',v_cash_count);
  perform public.fn_remember('rpc_void_purchase',p_key,v_hash,v_result);
  return v_result;
end;
$$;

create or replace function public.rpc_void_expense(
  p_id uuid, p_reason text, p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('id',p_id,'reason',p_reason));
  v_prev jsonb;
  v_old public.expenses;
  v_new public.expenses;
  v_txn public.financial_transactions;
  v_rev public.financial_transactions;
  v_count integer:=0;
  v_result jsonb;
begin
  perform public.fn_require('expense.reverse');
  if length(btrim(coalesce(p_reason,''))) < 3 then
    perform public.fn_raise('E_REQUIRED','a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.expenses where id=p_id for update;
  if not found then perform public.fn_raise('E_NOT_FOUND','expense not found'); end if;

  v_prev:=public.fn_replay('rpc_void_expense',p_key,v_hash);
  if v_prev is not null then return v_prev; end if;
  if v_old.status='void' then
    perform public.fn_raise('E_ALREADY_VOID','this expense is already void');
  end if;

  for v_txn in
    select * from public.financial_transactions
     where source_type='expense' and source_id=p_id and reverses_id is null
     order by id for update
  loop
    insert into public.financial_transactions
      (account_id,transaction_date,direction,amount,description,
       source_type,source_id,reverses_id,idempotency_key,created_by)
    values
      (v_txn.account_id,current_date,
       case when v_txn.direction='in' then 'out' else 'in' end,
       v_txn.amount,'إلغاء مصروف: '||coalesce(v_txn.description,''),
       'reversal',v_txn.id,v_txn.id,
       case when p_key is null then null else p_key||':reverse:'||v_count::text end,
       auth.uid())
    returning * into v_rev;
    v_count:=v_count+1;
  end loop;

  if v_count=0 then
    perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
      'the original cash movement for this expense was not found');
  end if;

  update public.expenses set status='void',void_reason=btrim(p_reason)
   where id=p_id returning * into v_new;

  perform public.fn_audit('void','expenses',p_id::text,to_jsonb(v_old),to_jsonb(v_new),p_reason);
  v_result:=to_jsonb(v_new)||jsonb_build_object('reversed_movements',v_count);
  perform public.fn_remember('rpc_void_expense',p_key,v_hash,v_result);
  return v_result;
end;
$$;

-- A transfer is a pair of linked legs. Reverse both once, and only if the
-- destination account still has the funds that would leave on reversal.
create or replace function public.rpc_void_transfer(
  p_transfer uuid, p_reason text, p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('transfer',p_transfer,'reason',p_reason));
  v_prev jsonb;
  v_accounts uuid[];
  v_leg_count integer;
  v_out_count integer;
  v_in_count integer;
  v_min numeric;
  v_max numeric;
  v_leg public.financial_transactions;
  v_rev public.financial_transactions;
  v_ids uuid[] := array[]::uuid[];
  v_result jsonb;
begin
  perform public.fn_require('account.transaction.reverse');
  if length(btrim(coalesce(p_reason,''))) < 3 then
    perform public.fn_raise('E_REQUIRED','a reason of at least 3 characters is required');
  end if;

  select array_agg(distinct account_id order by account_id)
    into v_accounts
    from public.financial_transactions
   where transfer_group_id=p_transfer and source_type='transfer';
  if coalesce(array_length(v_accounts,1),0)<>2 then
    perform public.fn_raise('E_NOT_FOUND','transfer must contain exactly two account legs');
  end if;

  perform 1 from public.financial_accounts
   where id=any(v_accounts) order by id for update;

  select count(*),
         count(*) filter(where direction='out'),
         count(*) filter(where direction='in'),
         min(amount),max(amount)
    into v_leg_count,v_out_count,v_in_count,v_min,v_max
    from public.financial_transactions
   where transfer_group_id=p_transfer and source_type='transfer';
  if v_leg_count<>2 or v_out_count<>1 or v_in_count<>1 or v_min<>v_max then
    perform public.fn_raise('E_INVALID_TRANSFER','transfer ledger legs are incomplete or inconsistent');
  end if;

  perform 1 from public.financial_transactions
   where transfer_group_id=p_transfer and source_type='transfer'
   order by id for update;

  v_prev:=public.fn_replay('rpc_void_transfer',p_key,v_hash);
  if v_prev is not null then return v_prev; end if;

  if exists (
    select 1 from public.financial_transactions r
     where r.reverses_id in (
       select id from public.financial_transactions
        where transfer_group_id=p_transfer and source_type='transfer')
  ) then
    perform public.fn_raise('E_ALREADY_REVERSED','this transfer was already cancelled');
  end if;

  for v_leg in
    select * from public.financial_transactions
     where transfer_group_id=p_transfer and source_type='transfer'
     order by id
  loop
    if v_leg.direction='in' then
      perform public.fn_assert_funds(v_leg.account_id,-v_leg.amount);
    end if;

    insert into public.financial_transactions
      (account_id,transaction_date,direction,amount,description,
       source_type,source_id,reverses_id,idempotency_key,created_by)
    values
      (v_leg.account_id,current_date,
       case when v_leg.direction='in' then 'out' else 'in' end,
       v_leg.amount,'إلغاء تحويل: '||coalesce(v_leg.description,''),
       'reversal',v_leg.id,v_leg.id,
       case when p_key is null then null else p_key||':reverse:'||coalesce(array_length(v_ids,1),0)::text end,
       auth.uid())
    returning * into v_rev;
    v_ids:=array_append(v_ids,v_rev.id);
  end loop;

  perform public.fn_audit('void_transfer','financial_transactions',p_transfer::text,
                          null,jsonb_build_object('reversal_ids',to_jsonb(v_ids)),p_reason);
  v_result:=jsonb_build_object('transfer_group_id',p_transfer,'reversal_ids',to_jsonb(v_ids),'legs',array_length(v_ids,1));
  perform public.fn_remember('rpc_void_transfer',p_key,v_hash,v_result);
  return v_result;
end;
$$;

commit;
