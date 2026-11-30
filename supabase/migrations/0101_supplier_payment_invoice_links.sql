-- ============================================================================
-- 0101 — Link supplier payments to the purchase invoice they settle.
--
-- Supplier balances remain a supplier-level subledger. This adds invoice-level
-- traceability and prevents a payment from being allocated beyond that
-- purchase's unpaid amount. Unallocated payments remain valid on-account
-- payments, preserving the existing workflow.
-- ============================================================================
begin;

alter table public.supplier_payments
  add column if not exists purchase_id uuid references public.purchases(id);

create index if not exists supplier_payments_purchase_active_idx
  on public.supplier_payments(purchase_id, payment_date)
  where status = 'active' and purchase_id is not null;

comment on column public.supplier_payments.purchase_id is
  'Optional purchase invoice settled by this supplier payment; null means on-account payment.';

create or replace function public.rpc_pay_supplier(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row public.supplier_payments;
  v_sup public.suppliers;
  v_purchase public.purchases;
  v_amount numeric := public.fn_money(coalesce((p ->> 'amount')::numeric, 0));
  v_date date := coalesce(nullif(p ->> 'date', '')::date, current_date);
  v_account uuid := nullif(p ->> 'account', '')::uuid;
  v_method text := nullif(p ->> 'method', '');
  v_purchase_id uuid := nullif(p ->> 'purchase_id', '')::uuid;
  v_invoice_due numeric;
begin
  perform public.fn_require('supplier.payment.create');

  -- Serialize all payments for one supplier; then lock the selected invoice
  -- before calculating its outstanding amount.
  select * into v_sup from public.suppliers
   where id = nullif(p ->> 'supplier', '')::uuid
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

  if v_purchase_id is not null then
    select * into v_purchase from public.purchases
     where id = v_purchase_id
       and supplier_id = v_sup.id
       and status = 'active'
     for update;
    if not found then
      perform public.fn_raise('E_INVALID', 'the purchase invoice is not active or does not belong to this supplier');
    end if;

    select public.fn_money(
      v_purchase.items_total + v_purchase.shipping
      - coalesce(v_purchase.paid_now, 0)
      - coalesce(sum(sp.amount) filter (where sp.status = 'active'), 0)
    )
      into v_invoice_due
      from public.supplier_payments sp
     where sp.purchase_id = v_purchase_id;

    if v_invoice_due <= 0 then
      perform public.fn_raise('E_INVALID', 'the purchase invoice is already settled');
    end if;
    if v_amount > v_invoice_due + 0.005 then
      perform public.fn_raise('E_INVALID',
        'the payment exceeds the invoice outstanding amount (' || v_invoice_due || ')');
    end if;
  end if;

  perform public.fn_assert_funds(v_account, -v_amount);

  insert into public.supplier_payments
    (code, supplier_id, account_id, payment_date, amount, method_code,
     reference_no, notes, purchase_id, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('SPY'), v_sup.id, v_account, v_date, v_amount, v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p ->> 'reference', '')), '') end,
     nullif(btrim(coalesce(p ->> 'notes', '')), ''),
     v_purchase_id, p_key, v_hash, auth.uid())
  returning * into v_row;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description, method_code,
     reference_no, source_type, source_id, created_by)
  values
    (v_account, v_date, 'out', v_amount,
     'سداد للمورد ' || v_sup.name || ' — ' || v_row.code
       || case when v_purchase_id is null then '' else ' — فاتورة ' || v_purchase.code end,
     v_method,
     case when v_method = 'cash' then null
          else nullif(btrim(coalesce(p ->> 'reference', '')), '') end,
     'supplier_payment', v_row.id, auth.uid());

  perform public.fn_audit('insert', 'supplier_payments', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_pay_supplier', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

commit;
