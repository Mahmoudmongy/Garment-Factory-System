-- =============================================================================
-- 0022 — Customer payments
--
-- 0007 created customer_payments and payment_allocations and defined the
-- receivables view over them, but nothing ever wrote a row: there was no RPC,
-- so a receipt could not be recorded from any screen. This adds the three
-- writes the schema was designed for.
--
-- Every payment posts to the cash ledger through the same choke point as the
-- other money movements, so an account balance always agrees with the receipts
-- listed against it.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_record_payment(p_customer, p_account, p_amount, p_date, p_receipt_no,
--                    p_notes, p_invoice, p_method, p_key)
--
-- Money comes in: the account is debited up, the customer's debt falls. When
-- p_invoice is given the receipt is allocated to it in the same transaction, so
-- a payment recorded against an invoice can never leave the invoice unpaid and
-- the money unapplied.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_record_payment(
  p_customer   uuid,
  p_account    uuid,
  p_amount     numeric,
  p_date       date default current_date,
  p_receipt_no text default null,
  p_notes      text default null,
  p_invoice    uuid default null,
  p_method     text default 'cash',
  p_key        text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                     'customer', p_customer, 'account', p_account,
                     'amount', p_amount, 'date', p_date, 'invoice', p_invoice));
  v_prev    jsonb;
  v_row     public.customer_payments;
  v_amt     numeric := public.fn_money(coalesce(p_amount, 0));
  v_method  text := coalesce(nullif(btrim(p_method), ''), 'cash');
  v_inv     public.invoices;
  v_alloc   numeric;
  v_result  jsonb;
begin
  perform public.fn_require('customer.payment.create');

  v_prev := public.fn_replay('rpc_record_payment', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the receiving account');
  end if;
  if v_amt <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the date is required and cannot be in the future');
  end if;
  if v_method not in ('cash', 'cheque', 'bank_transfer') then
    perform public.fn_raise('E_INVALID', 'unknown payment method');
  end if;

  if not exists (select 1 from public.customers where id = p_customer) then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  if p_invoice is not null then
    select * into v_inv from public.invoices where id = p_invoice;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'invoice not found');
    end if;
    if v_inv.customer_id <> p_customer then
      perform public.fn_raise('E_INVALID', 'that invoice belongs to another customer');
    end if;
    if v_inv.status <> 'active' then
      perform public.fn_raise('E_ALREADY_VOID', 'that invoice is void');
    end if;
    v_alloc := public.fn_money(v_amt);
  end if;

  insert into public.customer_payments
    (code, customer_id, account_id, amount, payment_date, method_code,
     reference_no, notes, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PAY'), p_customer, p_account, v_amt, p_date, v_method,
     nullif(btrim(coalesce(p_receipt_no, '')), ''),
     nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_row;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     method_code, reference_no, source_type, source_id, created_by)
  values
    (p_account, p_date, 'in', v_amt,
     'تحصيل من عميل: ' || v_row.code,
     v_method, v_row.reference_no, 'customer_payment', v_row.id, auth.uid());

  if v_alloc is not null then
    insert into public.payment_allocations (payment_id, invoice_id, amount)
    values (v_row.id, p_invoice, v_alloc);
  end if;

  perform public.fn_audit('insert', 'customer_payments', v_row.id::text, null,
                          to_jsonb(v_row));
  v_result := to_jsonb(v_row);
  perform public.fn_remember('rpc_record_payment', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_void_payment(p_id, p_reason, p_key)
--
-- Voiding a receipt leaves the money movement behind as a reversal, the way
-- every other document does, so the account history keeps both sides.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_void_payment(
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
  v_old public.customer_payments;
  v_new public.customer_payments;
  v_txn public.financial_transactions;
begin
  perform public.fn_require('customer.payment.void');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.customer_payments where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'payment not found');
  end if;
  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this payment is already void');
  end if;

  update public.customer_payments
     set status = 'void', void_reason = btrim(p_reason)
   where id = p_id
  returning * into v_new;

  select * into v_txn from public.financial_transactions
   where source_type = 'customer_payment' and source_id = p_id and reverses_id is null
   limit 1;

  if found then
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, reverses_id, created_by)
    values
      (v_txn.account_id, current_date,
       case when v_txn.direction = 'in' then 'out' else 'in' end,
       v_txn.amount, 'إلغاء تحصيل: ' || coalesce(v_txn.description, ''),
       'reversal', v_txn.id, v_txn.id, auth.uid());
  end if;

  perform public.fn_audit('void', 'customer_payments', p_id::text,
                          to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_allocate_payment(p_payment, p_invoice, p_amount, p_key)
--
-- Applies an existing unallocated receipt to an invoice, for when the money
-- arrived before the invoice did.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_allocate_payment(
  p_payment uuid,
  p_invoice uuid,
  p_amount  numeric,
  p_key     text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                     'payment', p_payment, 'invoice', p_invoice, 'amount', p_amount));
  v_prev    jsonb;
  v_pay     public.customer_payments;
  v_inv     public.invoices;
  v_amt     numeric := public.fn_money(coalesce(p_amount, 0));
  v_free    numeric;
  v_due     numeric;
  v_row     public.payment_allocations;
  v_result  jsonb;
begin
  perform public.fn_require('customer.payment.allocate');

  v_prev := public.fn_replay('rpc_allocate_payment', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_amt <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;

  select * into v_pay from public.customer_payments where id = p_payment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'payment not found');
  end if;
  if v_pay.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'that payment is void');
  end if;

  select * into v_inv from public.invoices where id = p_invoice;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'invoice not found');
  end if;
  if v_inv.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'that invoice is void');
  end if;
  if v_inv.customer_id <> v_pay.customer_id then
    perform public.fn_raise('E_INVALID', 'the invoice and the payment belong to different customers');
  end if;

  select public.fn_money(v_pay.amount - coalesce(sum(a.amount), 0)) into v_free
    from public.payment_allocations a where a.payment_id = p_payment;
  v_free := coalesce(v_free, public.fn_money(v_pay.amount));
  if v_amt > v_free then
    perform public.fn_raise('E_INVALID',
      'only ' || v_free || ' of that payment is still unallocated');
  end if;

  select public.fn_money(v_inv.subtotal - coalesce(sum(a.amount), 0)) into v_due
    from public.payment_allocations a where a.invoice_id = p_invoice;
  v_due := coalesce(v_due, public.fn_money(v_inv.subtotal));
  if v_amt > v_due then
    perform public.fn_raise('E_INVALID',
      'only ' || v_due || ' is still due on that invoice');
  end if;

  insert into public.payment_allocations (payment_id, invoice_id, amount)
  values (p_payment, p_invoice, v_amt)
  returning * into v_row;

  perform public.fn_audit('insert', 'payment_allocations', v_row.id::text, null,
                          to_jsonb(v_row));
  v_result := to_jsonb(v_row);
  perform public.fn_remember('rpc_allocate_payment', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- -----------------------------------------------------------------------------
-- The payments screen reads the receipt number, which the table stores as
-- reference_no. One view keeps the naming in a single place.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_payments cascade;
create or replace view public.v_ui_payments as
  select
    p.id,
    p.code,
    p.customer_id,
    c.name                                as customer_name,
    p.account_id,
    p.amount,
    p.payment_date,
    p.method_code,
    p.reference_no,
    p.reference_no                        as receipt_no,
    p.cheque_due_date,
    p.notes,
    p.status,
    p.void_reason,
    p.created_at,
    coalesce(al.allocated, 0)             as allocated_amount,
    public.fn_money(p.amount - coalesce(al.allocated, 0)) as unallocated_amount
  from public.customer_payments p
  join public.customers c on c.id = p.customer_id
  left join (
    select payment_id, public.fn_money(sum(amount)) as allocated
      from public.payment_allocations
     group by payment_id
  ) al on al.payment_id = p.id;

alter view public.v_ui_payments set (security_invoker = true);
revoke all on public.v_ui_payments from anon;
grant select on public.v_ui_payments to authenticated;
