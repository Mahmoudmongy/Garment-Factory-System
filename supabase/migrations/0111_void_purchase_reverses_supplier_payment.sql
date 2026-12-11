-- ============================================================================
-- 0111 — إلغاء الشراء يعكس سداد المورد المرتبط بنفس الفاتورة.
--
-- الخلل (نسخة 0097): rpc_void_purchase كانت بتعكس حركات المخزون وحركة
-- الخزنة بتاعة الجزء المدفوع وقت الشراء (paid_now)، بس ما كانتش بتمس
-- supplier_payments المرتبطة بالفاتورة عبر purchase_id (من 0101).
-- النتيجة: بعد إلغاء الشراء السداد كان بيبقى active ويتخصم من رصيد
-- المورد رغم إن الفاتورة نفسها اتلغت وفلوسها رجعت/ما بقيتش مستحقة.
--
-- الإصلاح: في نفس المعاملة، كل سداد نشط مرتبط بالفاتورة بيتعكس:
-- حركته النقدية بتتعكس، وبيتعلّم void بنفس سبب الإلغاء، وبيتسجل في
-- سجل التدقيق — وبنفس صرامة rpc_void_supplier_payment (سداد من غير
-- حركة نقدية أصيلة يوقف الإلغاء كله ويرجّعه). المدفوعات العامة
-- (purchase_id null) ما بتتلمسش لأنها على حساب المورد مش على الفاتورة.
-- ============================================================================
begin;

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
  v_pay public.supplier_payments;
  v_pay_new public.supplier_payments;
  v_available numeric;
  v_bad boolean;
  v_cash_count integer:=0;
  v_stock_count integer:=0;
  v_sup_payments integer:=0;
  v_sup_cash integer:=0;
  v_sup_seq integer:=0;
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

  -- Reverse the supplier settlements linked to this invoice: their cash
  -- movements are reversed and the payments are marked void in the same
  -- transaction, so the supplier balance stops counting money paid
  -- against a purchase that no longer exists.
  if v_old.supplier_id is not null then
    perform 1 from public.suppliers where id=v_old.supplier_id for update;
  end if;

  for v_pay in
    select * from public.supplier_payments
     where purchase_id=p_id and status='active'
     order by id for update
  loop
    v_sup_cash:=0;
    for v_txn in
      select * from public.financial_transactions
       where source_type='supplier_payment' and source_id=v_pay.id and reverses_id is null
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
         case when p_key is null then null else p_key||':supplier:'||v_sup_seq::text end,
         auth.uid())
      returning * into v_rev;
      v_sup_cash:=v_sup_cash+1;
      v_sup_seq:=v_sup_seq+1;
    end loop;

    if v_sup_cash=0 then
      perform public.fn_raise('E_MISSING_FINANCIAL_TRANSACTION',
        'a supplier payment linked to this purchase has no cash movement to reverse');
    end if;

    update public.supplier_payments
       set status='void', void_reason=btrim(p_reason)
     where id=v_pay.id
    returning * into v_pay_new;

    perform public.fn_audit('void','supplier_payments',v_pay.id::text,
                            to_jsonb(v_pay),to_jsonb(v_pay_new),p_reason);
    v_sup_payments:=v_sup_payments+1;
  end loop;

  update public.purchases set status='void',void_reason=btrim(p_reason)
   where id=p_id returning * into v_new;

  perform public.fn_audit('void','purchases',p_id::text,to_jsonb(v_old),to_jsonb(v_new),p_reason);
  v_result:=to_jsonb(v_new)||jsonb_build_object(
    'reversed_stock_movements',v_stock_count,'reversed_cash_movements',v_cash_count,
    'reversed_supplier_payments',v_sup_payments);
  perform public.fn_remember('rpc_void_purchase',p_key,v_hash,v_result);
  return v_result;
end;
$$;

commit;
