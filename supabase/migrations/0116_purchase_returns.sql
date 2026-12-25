-- ============================================================================
-- 0116 — مرتجع مشتريات جزئي (مستند مستقل)
--
-- يسمح بإرجاع كمية من بند شراء إلى المورد دون إلغاء الفاتورة كلها:
--   * المخزون: تخرج الكمية من مخازن المصنع النشطة (مستلزمات/تام) بنفس توزيع
--     الصرف، وبقيمة تكلفة بند الشراء.
--   * المورد: قيمة المرتجع تُخصم من مستحقه. لو المورد رد نقدًا، تُسجل حركة
--     قبض مرتبطة بالمستند، فلا يُخصم المبلغ مرتين.
--   * لا تُلمس بنود الفاتورة الأصلية؛ الكميات المرتجعة تُجمع من مستندات
--     المرتجع السارية، ومن ثم يظل أثر كل خطوة قابلًا للمراجعة والإلغاء.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------- tables
create table if not exists public.purchase_returns (
  id               uuid primary key default gen_random_uuid(),
  code             text not null unique,
  purchase_id      uuid not null references public.purchases (id),
  supplier_id      uuid references public.suppliers (id),
  return_date      date not null default current_date,
  reason           text not null,
  total            numeric(14,2) not null default 0 check (total >= 0),
  refund_account_id uuid references public.financial_accounts (id),
  refunded_amount  numeric(14,2) not null default 0 check (refunded_amount >= 0),
  status           text not null default 'active' check (status in ('active', 'void')),
  void_reason      text,
  idempotency_key  text,
  request_hash     text,
  created_by       uuid,
  created_at       timestamptz not null default now(),
  check (refunded_amount <= total)
);

create index if not exists purchase_returns_purchase_idx on public.purchase_returns (purchase_id);
create index if not exists purchase_returns_supplier_idx on public.purchase_returns (supplier_id);
create index if not exists purchase_returns_date_idx on public.purchase_returns (return_date);

create table if not exists public.purchase_return_lines (
  id               uuid primary key default gen_random_uuid(),
  return_id        uuid not null references public.purchase_returns (id) on delete cascade,
  purchase_line_id uuid not null references public.purchase_lines (id),
  item_id          uuid not null references public.items (id),
  quantity         numeric not null check (quantity > 0),
  unit             text not null,
  unit_cost        numeric(14,2) not null check (unit_cost >= 0),
  unique (return_id, purchase_line_id)
);

create index if not exists purchase_return_lines_return_idx on public.purchase_return_lines (return_id);
create index if not exists purchase_return_lines_line_idx on public.purchase_return_lines (purchase_line_id);

alter table public.inventory_transactions drop constraint if exists inventory_transactions_source_type_check;
alter table public.inventory_transactions add constraint inventory_transactions_source_type_check
  check (source_type in ('customer_receipt', 'purchase', 'production', 'customer_return',
                         'manual', 'transfer', 'opening', 'reversal', 'purchase_return'));

alter table public.financial_transactions drop constraint if exists financial_transactions_source_type_check;
alter table public.financial_transactions add constraint financial_transactions_source_type_check
  check (source_type in ('expense', 'purchase', 'customer_payment', 'worker_payment',
                         'transfer', 'manual', 'opening', 'reversal', 'salary',
                         'supplier_payment', 'purchase_return'));

-- ---------------------------------------------------------------------- RLS
alter table public.purchase_returns enable row level security;
alter table public.purchase_return_lines enable row level security;
drop policy if exists read_purchase_returns on public.purchase_returns;
create policy read_purchase_returns on public.purchase_returns
  for select using (public.has_permission('expense.view'));
drop policy if exists read_purchase_return_lines on public.purchase_return_lines;
create policy read_purchase_return_lines on public.purchase_return_lines
  for select using (public.has_permission('expense.view'));
grant select on public.purchase_returns to authenticated;
grant select on public.purchase_return_lines to authenticated;

-- ---------------------------------------------------------------------- supplier balance
create or replace view public.v_supplier_balances as
with pur as (
  select supplier_id,
         coalesce(sum(items_total + shipping), 0) as purchases_total,
         coalesce(sum(paid_now), 0)               as paid_at_purchase
    from public.purchases
   where status = 'active' and supplier_id is not null
   group by supplier_id
), ret as (
  select supplier_id, coalesce(sum(total), 0) as total
    from public.purchase_returns
   where status = 'active' and supplier_id is not null
   group by supplier_id
), refund as (
  select supplier_id, coalesce(sum(refunded_amount), 0) as total
    from public.purchase_returns
   where status = 'active' and supplier_id is not null
   group by supplier_id
), pay as (
  select supplier_id, coalesce(sum(amount), 0) as total
    from public.supplier_payments
   where status = 'active'
   group by supplier_id
)
select s.id as supplier_id,
       s.code,
       s.name,
       coalesce(pur.purchases_total, 0) as purchases_total,
       coalesce(pur.paid_at_purchase, 0) + coalesce(pay.total, 0) as paid_total,
       coalesce(pur.purchases_total, 0)
         - coalesce(ret.total, 0)
         - coalesce(pur.paid_at_purchase, 0)
         - coalesce(pay.total, 0)
         + coalesce(refund.total, 0) as outstanding_balance,
       coalesce(ret.total, 0) as returns_total,
       coalesce(refund.total, 0) as refunded_total
  from public.suppliers s
  left join pur on pur.supplier_id = s.id
  left join ret on ret.supplier_id = s.id
  left join refund on refund.supplier_id = s.id
  left join pay on pay.supplier_id = s.id;

alter view public.v_supplier_balances set (security_invoker = true);
grant select on public.v_supplier_balances to authenticated;

create or replace view public.v_ui_purchase_returns as
select r.id,
       r.code,
       r.purchase_id,
       p.code as purchase_code,
       r.supplier_id,
       coalesce(s.name, p.supplier) as supplier_name,
       r.return_date,
       r.reason,
       r.total,
       r.refunded_amount,
       r.status,
       r.void_reason,
       r.created_at
  from public.purchase_returns r
  join public.purchases p on p.id = r.purchase_id
  left join public.suppliers s on s.id = r.supplier_id;

alter view public.v_ui_purchase_returns set (security_invoker = true);
grant select on public.v_ui_purchase_returns to authenticated;

-- ---------------------------------------------------------------------- returnable lines
create or replace function public.rpc_purchase_returnable(p_purchase uuid)
returns table (
  purchase_line_id uuid,
  item_id uuid,
  item_code text,
  item_name text,
  unit text,
  purchased_quantity numeric,
  returned_quantity numeric,
  remaining_quantity numeric,
  unit_cost numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  perform public.fn_require('inventory.return');
  if p_purchase is null then
    perform public.fn_raise('E_REQUIRED', 'pick a purchase');
  end if;
  if not exists (select 1 from public.purchases where id = p_purchase and status = 'active') then
    perform public.fn_raise('E_NOT_FOUND', 'active purchase not found');
  end if;

  return query
    select pl.id,
           pl.item_id,
           i.code,
           i.name,
           pl.unit,
           pl.quantity,
           coalesce(r.qty, 0),
           pl.quantity - coalesce(r.qty, 0),
           pl.unit_cost
      from public.purchase_lines pl
      join public.items i on i.id = pl.item_id
      left join (
        select prl.purchase_line_id, sum(prl.quantity) as qty
          from public.purchase_return_lines prl
          join public.purchase_returns pr on pr.id = prl.return_id
         where pr.status = 'active'
         group by prl.purchase_line_id
      ) r on r.purchase_line_id = pl.id
     where pl.purchase_id = p_purchase
       and pl.quantity - coalesce(r.qty, 0) > 0.0001
     order by i.name;
end;
$$;

-- ---------------------------------------------------------------------- create return
create or replace function public.rpc_create_purchase_return(
  p_purchase uuid,
  p_date date,
  p_lines jsonb,
  p_reason text,
  p_refund_account uuid default null,
  p_refund_amount numeric default 0,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
                   'purchase', p_purchase, 'date', p_date, 'lines', p_lines,
                   'reason', p_reason, 'refund_account', p_refund_account,
                   'refund_amount', p_refund_amount));
  v_prev jsonb;
  v_purchase public.purchases;
  v_ret public.purchase_returns;
  v_line jsonb;
  v_pl public.purchase_lines;
  v_item public.items;
  v_qty numeric;
  v_returned numeric;
  v_remaining numeric;
  v_total numeric := 0;
  v_refund numeric;
  v_line_no integer := 0;
  v_wh_no integer;
  v_wh uuid;
  v_avail numeric;
  v_take numeric;
  v_left numeric;
begin
  perform public.fn_require('inventory.return');

  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a reason of at least 3 characters');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_create_purchase_return'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_create_purchase_return', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  /* قفل الفاتورة نفسها: مرتجعان مختلفان في نفس اللحظة لا يتجاوزان الكمية. */
  select * into v_purchase from public.purchases where id = p_purchase for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'purchase not found');
  end if;
  if v_purchase.status <> 'active' then
    perform public.fn_raise('E_INVALID', 'cannot return against a void purchase');
  end if;

  insert into public.purchase_returns
    (code, purchase_id, supplier_id, return_date, reason, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PRT'), p_purchase, v_purchase.supplier_id, p_date,
     btrim(p_reason), p_key, v_hash, auth.uid())
  returning * into v_ret;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    if nullif(v_line ->> 'purchase_line_id', '') is null then
      perform public.fn_raise('E_REQUIRED', 'pick a purchase line on every row');
    end if;
    v_qty := coalesce((v_line ->> 'quantity')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    select * into v_pl
      from public.purchase_lines
     where id = (v_line ->> 'purchase_line_id')::uuid
       and purchase_id = p_purchase;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'purchase line not found in this invoice');
    end if;

    select * into v_item from public.items where id = v_pl.item_id;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;

    select coalesce(sum(prl.quantity), 0) into v_returned
      from public.purchase_return_lines prl
      join public.purchase_returns pr on pr.id = prl.return_id
     where prl.purchase_line_id = v_pl.id and pr.status = 'active';

    v_remaining := v_pl.quantity - v_returned;
    if v_qty > v_remaining + 0.0001 then
      perform public.fn_raise('E_INVALID',
        'return quantity exceeds the remaining quantity of ' || v_item.name);
    end if;

    v_total := v_total + (v_qty * v_pl.unit_cost);

    perform public.fn_lock_stock(v_pl.item_id, 'factory', null);
    v_left := v_qty;
    v_wh_no := 0;
    for v_wh in
      select w.id
        from public.warehouses w
       where w.is_active and w.kind in ('factory_consumables', 'finished_goods')
       order by w.created_at, w.id
    loop
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_pl.item_id
         and t.warehouse_id = v_wh
         and t.ownership = 'factory'
         and t.customer_id is null;

      v_take := least(v_left, greatest(coalesce(v_avail, 0), 0));
      if v_take > 0.000000001 then
        v_wh_no := v_wh_no + 1;
        insert into public.inventory_transactions
          (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
           unit_cost, ownership, source_type, source_id, notes, idempotency_key, created_by)
        values
          (p_date, 'return', 'out', v_pl.item_id, v_wh, v_take, v_pl.unit,
           v_pl.unit_cost, 'factory', 'purchase_return', v_ret.id,
           btrim(p_reason),
           case when p_key is null or p_key = '' then null
                else p_key || ':l' || v_line_no || ':w' || v_wh_no end,
           auth.uid());
        v_left := v_left - v_take;
      end if;
      exit when v_left <= 0.000000001;
    end loop;

    if v_left > 0.000000001 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'requested quantity of ' || v_item.name || ' is more than the balance');
    end if;

    insert into public.purchase_return_lines
      (return_id, purchase_line_id, item_id, quantity, unit, unit_cost)
    values
      (v_ret.id, v_pl.id, v_pl.item_id, v_qty, v_pl.unit, v_pl.unit_cost);
  end loop;

  v_total := public.fn_money(v_total);
  v_refund := public.fn_money(coalesce(p_refund_amount, 0));
  if v_refund < 0 then
    perform public.fn_raise('E_INVALID', 'refund amount cannot be negative');
  end if;
  if v_refund > v_total then
    perform public.fn_raise('E_INVALID', 'refund amount cannot exceed the return total');
  end if;
  if v_refund > 0 and p_refund_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the account that received the refund');
  end if;

  update public.purchase_returns
     set total = v_total,
         refund_account_id = p_refund_account,
         refunded_amount = v_refund
   where id = v_ret.id
   returning * into v_ret;

  if v_refund > 0 then
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, created_by)
    values
      (p_refund_account, p_date, 'in', v_refund,
       'مرتجع مشتريات ' || v_ret.code,
       'purchase_return', v_ret.id, auth.uid());
  end if;

  perform public.fn_audit('insert', 'purchase_returns', v_ret.id::text, null, to_jsonb(v_ret));
  perform public.fn_remember('rpc_create_purchase_return', p_key, v_hash,
    to_jsonb(v_ret) || jsonb_build_object('lines', v_line_no));
  return to_jsonb(v_ret) || jsonb_build_object('lines', v_line_no);
end;
$$;

-- ---------------------------------------------------------------------- void return
create or replace function public.rpc_void_purchase_return(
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
  v_ret public.purchase_returns;
  v_inv public.inventory_transactions;
  v_txn public.financial_transactions;
  v_stock_count integer := 0;
  v_cash_count integer := 0;
  v_result jsonb;
begin
  perform public.fn_require('inventory.reverse');
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a reason of at least 3 characters');
  end if;

  select * into v_ret from public.purchase_returns where id = p_id for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'purchase return not found');
  end if;
  v_prev := public.fn_replay('rpc_void_purchase_return', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;
  if v_ret.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this purchase return is already void');
  end if;

  for v_inv in
    select * from public.inventory_transactions
     where source_type = 'purchase_return' and source_id = p_id
     order by id for update
  loop
    if exists (select 1 from public.inventory_transactions where reverses_id = v_inv.id) then
      perform public.fn_raise('E_ALREADY_REVERSED', 'a purchase return movement was already reversed');
    end if;
    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, source_type, source_id, reverses_id, notes, created_by)
    values
      (current_date, 'return', 'in', v_inv.item_id, v_inv.warehouse_id, v_inv.quantity,
       v_inv.unit, v_inv.unit_cost, v_inv.ownership, 'reversal', p_id, v_inv.id,
       btrim(p_reason), auth.uid());
    v_stock_count := v_stock_count + 1;
  end loop;

  if v_stock_count = 0 then
    perform public.fn_raise('E_MISSING_INVENTORY_MOVEMENT',
      'the return has no stock movements to reverse');
  end if;

  for v_txn in
    select * from public.financial_transactions
     where source_type = 'purchase_return' and source_id = p_id and reverses_id is null
     order by id for update
  loop
    if v_txn.direction = 'in' then
      perform public.fn_assert_funds(v_txn.account_id, -v_txn.amount);
    end if;
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, reverses_id, created_by)
    values
      (v_txn.account_id, current_date,
       case when v_txn.direction = 'in' then 'out' else 'in' end,
       v_txn.amount,
       'إلغاء مرتجع مشتريات: ' || coalesce(v_txn.description, ''),
       'reversal', v_txn.id, v_txn.id, auth.uid());
    v_cash_count := v_cash_count + 1;
  end loop;

  update public.purchase_returns
     set status = 'void', void_reason = btrim(p_reason)
   where id = p_id
   returning * into v_ret;

  v_result := to_jsonb(v_ret) || jsonb_build_object(
    'reversed_stock_movements', v_stock_count,
    'reversed_cash_movements', v_cash_count);
  perform public.fn_audit('void', 'purchase_returns', p_id::text, null, to_jsonb(v_ret), p_reason);
  perform public.fn_remember('rpc_void_purchase_return', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- احترام المرتجعات السارية عند إلغاء الفاتورة كلها.
CREATE OR REPLACE FUNCTION public.rpc_void_purchase(p_id uuid, p_reason text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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

  if exists (select 1 from public.purchase_returns
              where purchase_id = p_id and status = 'active') then
    perform public.fn_raise('E_INVALID',
      'this purchase has active returns; void them first');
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
$function$;

revoke all on function public.rpc_purchase_returnable(uuid) from public, anon;
grant execute on function public.rpc_purchase_returnable(uuid) to authenticated, service_role;
revoke all on function public.rpc_create_purchase_return(uuid, date, jsonb, text, uuid, numeric, text) from public, anon;
grant execute on function public.rpc_create_purchase_return(uuid, date, jsonb, text, uuid, numeric, text) to authenticated, service_role;
revoke all on function public.rpc_void_purchase_return(uuid, text, text) from public, anon;
grant execute on function public.rpc_void_purchase_return(uuid, text, text) to authenticated, service_role;

commit;
