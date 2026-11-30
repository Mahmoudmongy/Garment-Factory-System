-- ============================================================================
-- 0100 — Keep linked subledger documents and their source cash movements exact.
-- ============================================================================
begin;

-- A legacy invoice contributes directly to the customer receivable. If it has
-- an active credit note, voiding only the invoice would leave a free-standing
-- credit against a receivable that no longer exists. Delivery-backed invoices
-- are different: their receivable comes from deliveries, not the invoice row.
create or replace function public.rpc_void_invoice(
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
  v_hash text := public.fn_request_hash(jsonb_build_object('invoice', p_id, 'reason', p_reason));
  v_prev jsonb;
  v_old public.invoices;
  v_new public.invoices;
  v_customer uuid;
  v_blocked integer;
  v_credit_blocked integer;
begin
  perform public.fn_require('customer.invoice.void');

  select customer_id into v_customer from public.invoices where id = p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'invoice not found'); end if;
  perform 1 from public.customers where id = v_customer for update;

  v_prev := public.fn_replay('rpc_void_invoice', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.invoices where id = p_id for update;
  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this invoice is already void');
  end if;

  select count(*) into v_blocked
    from public.payment_allocations pa
    join public.customer_payments p on p.id = pa.payment_id and p.status = 'active'
   where pa.invoice_id = p_id;
  if v_blocked > 0 then
    perform public.fn_raise('E_INVOICE_HAS_PAYMENTS',
      'release the ' || v_blocked || ' payment(s) allocated to this invoice first');
  end if;

  if not exists (
    select 1 from public.invoice_delivery_lines where invoice_id = p_id
  ) then
    select count(*) into v_credit_blocked
      from public.credit_notes
     where invoice_id = p_id and status = 'active';
    if v_credit_blocked > 0 then
      perform public.fn_raise('E_INVOICE_HAS_CREDIT_NOTES',
        'void the active credit note(s) before voiding this legacy invoice');
    end if;
  end if;

  update public.invoices set status = 'void', void_reason = btrim(p_reason)
   where id = p_id returning * into v_new;
  perform public.fn_audit('void', 'invoices', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  perform public.fn_remember('rpc_void_invoice', p_key, v_hash, to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- Supplier payments are single-account, single-amount source documents. Never
-- reverse every matching row: that would over-credit cash if duplicate source
-- movements existed. Reject missing, duplicate, or mismatched source movements.
create or replace function public.rpc_void_supplier_payment(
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
  v_hash text := public.fn_request_hash(jsonb_build_object('id',p_id,'reason',p_reason));
  v_prev jsonb;
  v_supplier uuid;
  v_old public.supplier_payments;
  v_new public.supplier_payments;
  v_txn public.financial_transactions;
  v_rev public.financial_transactions;
  v_count integer;
  v_result jsonb;
begin
  perform public.fn_require('supplier.payment.void');
  if length(btrim(coalesce(p_reason,''))) < 3 then
    perform public.fn_raise('E_REQUIRED','a reason of at least 3 characters is required');
  end if;

  select supplier_id into v_supplier from public.supplier_payments where id=p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND','payment not found'); end if;
  perform 1 from public.suppliers where id=v_supplier for update;

  select * into v_old from public.supplier_payments where id=p_id for update;
  v_prev := public.fn_replay('rpc_void_supplier_payment',p_key,v_hash);
  if v_prev is not null then return v_prev; end if;
  if v_old.status='void' then
    perform public.fn_raise('E_ALREADY_VOID','this payment is already void');
  end if;

  select count(*)::integer into v_count
    from public.financial_transactions
   where source_type='supplier_payment' and source_id=p_id and reverses_id is null;
  if v_count=0 then
    perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
      'the original cash movement for this supplier payment was not found');
  elsif v_count<>1 then
    perform public.fn_raise('E_INVALID_FINANCIAL_TRANSACTION',
      'the original cash movement is duplicated for this supplier payment');
  end if;

  select * into v_txn
    from public.financial_transactions
   where source_type='supplier_payment' and source_id=p_id and reverses_id is null
   for update;

  if v_txn.direction<>'out'
     or v_txn.account_id is distinct from v_old.account_id
     or v_txn.amount is distinct from v_old.amount then
    perform public.fn_raise('E_INVALID_FINANCIAL_TRANSACTION',
      'the original cash movement does not match this supplier payment');
  end if;
  if exists(select 1 from public.financial_transactions where reverses_id=v_txn.id) then
    perform public.fn_raise('E_ALREADY_REVERSED','this supplier payment movement was already reversed');
  end if;

  update public.supplier_payments
     set status='void',void_reason=btrim(p_reason)
   where id=p_id returning * into v_new;

  insert into public.financial_transactions
    (account_id,transaction_date,direction,amount,description,
     source_type,source_id,reverses_id,idempotency_key,created_by)
  values
    (v_txn.account_id,current_date,'in',v_txn.amount,
     'إلغاء سداد مورد: '||coalesce(v_txn.description,''),
     'reversal',v_txn.id,v_txn.id,
     case when p_key is null then null else p_key||':reverse' end,
     auth.uid())
  returning * into v_rev;

  perform public.fn_audit('void','supplier_payments',p_id::text,to_jsonb(v_old),to_jsonb(v_new),p_reason);
  v_result:=to_jsonb(v_new)||jsonb_build_object('reversed_movements',1,'reversal',to_jsonb(v_rev));
  perform public.fn_remember('rpc_void_supplier_payment',p_key,v_hash,v_result);
  return v_result;
end;
$$;

-- Worker payouts are also one source cash movement. The legacy 'salary' source
-- name remains accepted, but there must still be exactly one matching outflow.
create or replace function public.rpc_void_worker_payment(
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
  v_hash text := public.fn_request_hash(jsonb_build_object('payment',p_id,'reason',p_reason));
  v_prev jsonb;
  v_employee uuid;
  v_old public.worker_payments;
  v_new public.worker_payments;
  v_txn public.financial_transactions;
  v_reversal public.financial_transactions;
  v_count integer;
  v_result jsonb;
begin
  perform public.fn_require('worker.payment.void');
  if length(btrim(coalesce(p_reason,''))) < 3 then
    perform public.fn_raise('E_REQUIRED','a reason of at least 3 characters is required');
  end if;

  select employee_id into v_employee from public.worker_payments where id=p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND','worker payment not found'); end if;
  perform 1 from public.employees where id=v_employee for update;

  select * into v_old from public.worker_payments where id=p_id for update;
  v_prev := public.fn_replay('rpc_void_worker_payment',p_key,v_hash);
  if v_prev is not null then return v_prev; end if;
  if v_old.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID','this worker payment is already void');
  end if;

  select count(*)::integer into v_count
    from public.financial_transactions
   where source_type in ('worker_payment','salary')
     and source_id=p_id and reverses_id is null;
  if v_count=0 then
    perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
      'the original cash movement for this worker payment was not found');
  elsif v_count<>1 then
    perform public.fn_raise('E_INVALID_FINANCIAL_TRANSACTION',
      'the original cash movement is duplicated for this worker payment');
  end if;

  select * into v_txn
    from public.financial_transactions
   where source_type in ('worker_payment','salary')
     and source_id=p_id and reverses_id is null
   for update;

  if v_txn.direction<>'out'
     or v_txn.account_id is distinct from v_old.account_id
     or v_txn.amount is distinct from v_old.amount then
    perform public.fn_raise('E_INVALID_FINANCIAL_TRANSACTION',
      'the original cash movement does not match this worker payment');
  end if;
  if exists(select 1 from public.financial_transactions where reverses_id=v_txn.id) then
    perform public.fn_raise('E_ALREADY_REVERSED','this worker payment movement was already reversed');
  end if;

  update public.worker_payments
     set status='void',
         void_reason=btrim(p_reason),
         voided_at=now(),
         voided_by=auth.uid()
   where id=p_id returning * into v_new;

  insert into public.financial_transactions
    (account_id,transaction_date,direction,amount,description,
     source_type,source_id,reverses_id,idempotency_key,created_by)
  values
    (v_txn.account_id,current_date,'in',v_txn.amount,
     'عكس دفعة عامل: '||v_old.code,
     'reversal',v_txn.id,v_txn.id,
     case when p_key is null then null else p_key||':reverse' end,
     auth.uid())
  returning * into v_reversal;

  perform public.fn_audit('void','worker_payments',p_id::text,to_jsonb(v_old),to_jsonb(v_new),p_reason);
  v_result:=to_jsonb(v_new)||jsonb_build_object('reversal',to_jsonb(v_reversal));
  perform public.fn_remember('rpc_void_worker_payment',p_key,v_hash,v_result);
  return v_result;
end;
$$;

commit;
