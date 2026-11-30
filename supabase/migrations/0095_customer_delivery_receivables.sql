-- ============================================================================
-- 0095 — مديونية العميل تنشأ من التسليم، والفاتورة توثّقها ولا تكررها.
--
-- القاعدة المعتمدة:
--   * كل إذن تسليم ينشئ مديونية = كمية الإذن × سعر القطعة وقت التسليم.
--   * الفاتورة تربط بالتسليمات وتعرض نفس المديونية؛ لا تضيف رصيداً جديداً.
--   * دفعات العميل، سواء قبل الفاتورة أو بعدها، تخصم من رصيد العميل.
--   * الدفعات السابقة غير المخصصة توزّع تلقائياً على الفاتورة الجديدة.
--
-- الفواتير القديمة التي لا ترتبط بتسليمات تظل مستحقات تاريخية حتى لا تضيع
-- أرصدة قائمة. لا يتم تغيير أي مستند تاريخي أو حركة خزنة.
-- ============================================================================

begin;

-- ---------------------------------------------------------------------------
-- 1. تثبيت سعر القطعة في إذن التسليم حتى لا يتغير الدين عند تعديل سعر الأمر.
-- السجلات القديمة تُرحّل بسعر الأمر الحالي؛ لا يوجد سعر تاريخي محفوظ لها.
-- ---------------------------------------------------------------------------
alter table public.deliveries
  add column if not exists unit_price numeric(14,2) not null default 0
  check (unit_price >= 0);

update public.deliveries d
   set unit_price = po.unit_price
  from public.production_orders po
 where po.id = d.order_id
   and d.unit_price = 0;

comment on column public.deliveries.unit_price is
  'سعر القطعة المثبت وقت التسليم؛ هو أساس مديونية العميل ولا يتغير بتعديل سعر الأمر.';

-- ---------------------------------------------------------------------------
-- 2. ربط كميات التسليم بالفاتورة. يمكن أن تغطي الفاتورة تسليمات مختارة،
-- ويمكن تقسيم التسليم على أكثر من فاتورة دون تجاوز الكمية المسلّمة.
-- ---------------------------------------------------------------------------
create table if not exists public.invoice_delivery_lines (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id) on delete restrict,
  delivery_line_id uuid not null references public.delivery_lines(id) on delete restrict,
  quantity integer not null check (quantity > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),
  created_at timestamptz not null default now(),
  unique (invoice_id, delivery_line_id)
);

create index if not exists invoice_delivery_lines_line_idx
  on public.invoice_delivery_lines(delivery_line_id);

alter table public.invoice_delivery_lines enable row level security;
revoke all on public.invoice_delivery_lines from public, anon, authenticated;
-- لا توجد سياسة قراءة مباشرة؛ الربط يُستهلك من Views محددة وRPCs مخولة.

-- ---------------------------------------------------------------------------
-- 3. View للتسليمات: إجمالي التسليم، المفوتر، والمتاح لفاتورة جديدة.
-- يستخدم سعر التسليم المثبت، لا سعر الأمر الحالي.
-- ---------------------------------------------------------------------------
drop view if exists public.v_ui_customer_deliveries cascade;
create view public.v_ui_customer_deliveries as
with billed as (
  select dl.delivery_id,
         sum(idl.quantity)::integer as invoiced_quantity
    from public.invoice_delivery_lines idl
    join public.invoices i on i.id = idl.invoice_id and i.status = 'active'
    join public.delivery_lines dl on dl.id = idl.delivery_line_id
   group by dl.delivery_id
)
select
  d.id,
  d.code,
  d.order_id,
  po.customer_id,
  po.code as order_code,
  po.model as model_name,
  d.delivery_date,
  d.quantity as delivered_quantity,
  d.unit_price,
  public.fn_money(d.quantity * d.unit_price) as amount,
  coalesce(b.invoiced_quantity, 0) as invoiced_quantity,
  greatest(d.quantity - coalesce(b.invoiced_quantity, 0), 0)::integer as available_quantity,
  public.fn_money(greatest(d.quantity - coalesce(b.invoiced_quantity, 0), 0) * d.unit_price)
    as available_amount
from public.deliveries d
join public.production_orders po on po.id = d.order_id
left join billed b on b.delivery_id = d.id;

alter view public.v_ui_customer_deliveries set (security_invoker = true);
revoke all on public.v_ui_customer_deliveries from anon;
grant select on public.v_ui_customer_deliveries to authenticated, service_role;

-- المالية تحتاج قراءة مستند التسليم وقيمته حتى لو لم يكن للمستخدم صلاحية
-- إدارة الإنتاج. هذه سياسات قراءة إضافية ولا تمنح أي صلاحية كتابة.
drop policy if exists deliveries_financial_read on public.deliveries;
create policy deliveries_financial_read on public.deliveries
  for select to authenticated
  using (public.has_permission('customer.financial.view'));

drop policy if exists delivery_lines_financial_read on public.delivery_lines;
create policy delivery_lines_financial_read on public.delivery_lines
  for select to authenticated
  using (public.has_permission('customer.financial.view'));

drop policy if exists production_orders_financial_read on public.production_orders;
create policy production_orders_financial_read on public.production_orders
  for select to authenticated
  using (public.has_permission('customer.financial.view'));

-- ---------------------------------------------------------------------------
-- 4. أرصدة العملاء: التسليمات هي أصل المديونية. الفواتير المرتبطة بالتسليمات
-- مستندات إثبات فقط. الفواتير القديمة غير المرتبطة بتسليم تظل ضمن الرصيد.
-- outstanding_balance يخصم كل التحصيلات، وليس المخصص منها فقط.
-- ---------------------------------------------------------------------------
create or replace view public.v_customer_balances as
with delivered as (
  select po.customer_id,
         coalesce(sum(d.quantity * d.unit_price), 0) as total
    from public.deliveries d
    join public.production_orders po on po.id = d.order_id
   group by po.customer_id
), legacy_inv as (
  select i.customer_id, coalesce(sum(i.subtotal), 0) as total
    from public.invoices i
   where i.status = 'active'
     and not exists (
       select 1 from public.invoice_delivery_lines idl
        where idl.invoice_id = i.id
     )
   group by i.customer_id
), cn as (
  select customer_id, coalesce(sum(amount), 0) as total
    from public.credit_notes
   where status = 'active'
   group by customer_id
), pay as (
  select customer_id, coalesce(sum(amount), 0) as total
    from public.customer_payments
   where status = 'active'
   group by customer_id
), alloc as (
  select p.customer_id, coalesce(sum(a.amount), 0) as total
    from public.payment_allocations a
    join public.customer_payments p on p.id = a.payment_id and p.status = 'active'
    join public.invoices i on i.id = a.invoice_id and i.status = 'active'
   group by p.customer_id
)
select
  c.id as customer_id,
  c.code,
  c.name,
  coalesce(delivered.total, 0) + coalesce(legacy_inv.total, 0) as invoiced_total,
  coalesce(cn.total, 0) as credit_notes_total,
  coalesce(pay.total, 0) as payments_total,
  coalesce(alloc.total, 0) as allocated_total,
  coalesce(delivered.total, 0) + coalesce(legacy_inv.total, 0) - coalesce(cn.total, 0)
    as ledger_balance,
  coalesce(delivered.total, 0) + coalesce(legacy_inv.total, 0)
    - coalesce(cn.total, 0) - coalesce(pay.total, 0) as outstanding_balance,
  coalesce(pay.total, 0) - coalesce(alloc.total, 0) as unallocated_advance
from public.customers c
left join delivered on delivered.customer_id = c.id
left join legacy_inv on legacy_inv.customer_id = c.id
left join cn on cn.customer_id = c.id
left join pay on pay.customer_id = c.id
left join alloc on alloc.customer_id = c.id;

alter view public.v_customer_balances set (security_invoker = true);
revoke all on public.v_customer_balances from anon;
grant select on public.v_customer_balances to authenticated, service_role;

-- Add an explicit flag to the invoice read model so the UI can distinguish
-- historical standalone invoices from invoices that only document deliveries.
create or replace view public.v_ui_invoices as
  select
    i.id,
    i.code,
    i.customer_id,
    c.name as customer_name,
    i.order_id,
    o.code as order_code,
    i.invoice_date,
    i.due_date,
    i.subtotal,
    i.subtotal as amount,
    i.notes,
    i.notes as description,
    i.status,
    i.void_reason,
    i.created_at,
    exists (select 1 from public.invoice_delivery_lines idl where idl.invoice_id = i.id)
      as has_delivery_lines
  from public.invoices i
  join public.customers c on c.id = i.customer_id
  left join public.production_orders o on o.id = i.order_id;

alter view public.v_ui_invoices set (security_invoker = true);
revoke all on public.v_ui_invoices from anon;
grant select on public.v_ui_invoices to authenticated;

-- ---------------------------------------------------------------------------
-- 5. إنشاء فاتورة من تسليمات محددة. السعر والكمية والإجمالي من قاعدة البيانات
-- فقط؛ لا يستقبل السيرفر مبلغاً يحدده المتصفح. القفل على العميل والأمر والتسليم
-- يمنع إنشاء فاتورتين متزامنتين لنفس الكمية.
-- ---------------------------------------------------------------------------
create or replace function public.rpc_create_delivery_invoice(
  p_customer uuid,
  p_deliveries uuid[],
  p_date date default current_date,
  p_description text default null,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'customer', p_customer, 'deliveries', to_jsonb(p_deliveries),
    'date', p_date, 'description', p_description
  ));
  v_prev jsonb;
  v_invoice public.invoices;
  v_total numeric(14,2);
  v_remaining numeric(14,2);
  v_pay record;
  v_free numeric(14,2);
  v_take numeric(14,2);
  v_order_count integer;
  v_first_order uuid;
  v_result jsonb;
begin
  perform public.fn_require('customer.invoice.create');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if coalesce(array_length(p_deliveries, 1), 0) = 0 then
    perform public.fn_raise('E_REQUIRED', 'pick at least one delivery');
  end if;
  if (select count(*) from unnest(p_deliveries) x) <>
     (select count(distinct x) from unnest(p_deliveries) x) then
    perform public.fn_raise('E_DUPLICATE', 'a delivery can be selected only once');
  end if;
  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the invoice date is required and cannot be in the future');
  end if;

  perform 1 from public.customers where id = p_customer for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  v_prev := public.fn_replay('rpc_create_delivery_invoice', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  -- Lock parent orders first, in a stable order, then the delivery documents.
  perform 1
    from public.production_orders po
   where po.id in (select d.order_id from public.deliveries d where d.id = any(p_deliveries))
   order by po.id
   for update;

  perform 1 from public.deliveries d
   where d.id = any(p_deliveries)
   order by d.id
   for update;

  if (select count(*) from public.deliveries d
       join public.production_orders po on po.id = d.order_id
      where d.id = any(p_deliveries) and po.customer_id = p_customer)
     <> cardinality(p_deliveries) then
    perform public.fn_raise('E_INVALID', 'one or more deliveries do not belong to this customer');
  end if;

  select public.fn_money(sum((dl.quantity - coalesce(billed.quantity, 0)) * d.unit_price))
    into v_total
    from public.deliveries d
    join public.delivery_lines dl on dl.delivery_id = d.id
    left join lateral (
      select sum(idl.quantity)::integer as quantity
        from public.invoice_delivery_lines idl
        join public.invoices i on i.id = idl.invoice_id and i.status = 'active'
       where idl.delivery_line_id = dl.id
    ) billed on true
   where d.id = any(p_deliveries)
     and dl.quantity > coalesce(billed.quantity, 0);

  if coalesce(v_total, 0) <= 0 then
    perform public.fn_raise('E_NO_UNINVOICED_DELIVERY',
      'the selected deliveries have no unbilled quantity');
  end if;

  select count(distinct d.order_id), (array_agg(distinct d.order_id order by d.order_id))[1]
    into v_order_count, v_first_order
    from public.deliveries d where d.id = any(p_deliveries);

  insert into public.invoices
    (code, customer_id, order_id, invoice_date, subtotal, notes,
     idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('INV'), p_customer,
     case when v_order_count = 1 then v_first_order else null end,
     p_date, v_total, nullif(btrim(coalesce(p_description, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_invoice;

  insert into public.invoice_delivery_lines
    (invoice_id, delivery_line_id, quantity, unit_price)
  select v_invoice.id, dl.id,
         dl.quantity - coalesce(billed.quantity, 0),
         d.unit_price
    from public.deliveries d
    join public.delivery_lines dl on dl.delivery_id = d.id
    left join lateral (
      select sum(idl.quantity)::integer as quantity
        from public.invoice_delivery_lines idl
        join public.invoices i on i.id = idl.invoice_id and i.status = 'active'
       where idl.delivery_line_id = dl.id
    ) billed on true
   where d.id = any(p_deliveries)
     and dl.quantity > coalesce(billed.quantity, 0);

  insert into public.invoice_lines (invoice_id, description, quantity, unit_price)
  select v_invoice.id,
         'إذن تسليم ' || d.code || ' — ' || po.code,
         sum(idl.quantity),
         d.unit_price
    from public.invoice_delivery_lines idl
    join public.delivery_lines dl on dl.id = idl.delivery_line_id
    join public.deliveries d on d.id = dl.delivery_id
    join public.production_orders po on po.id = d.order_id
   where idl.invoice_id = v_invoice.id
   group by d.id, d.code, po.code, d.unit_price
   order by d.code;

  -- Apply earlier customer advances automatically, oldest receipt first.
  v_remaining := v_total;
  for v_pay in
    select p.id, p.amount
      from public.customer_payments p
     where p.customer_id = p_customer and p.status = 'active'
     order by p.payment_date, p.created_at, p.id
     for update
  loop
    exit when v_remaining <= 0;
    select public.fn_money(v_pay.amount - coalesce(sum(a.amount), 0))
      into v_free
      from public.payment_allocations a
     where a.payment_id = v_pay.id;
    v_free := coalesce(v_free, public.fn_money(v_pay.amount));
    v_take := least(v_free, v_remaining);
    if v_take > 0 then
      insert into public.payment_allocations(payment_id, invoice_id, amount)
      values (v_pay.id, v_invoice.id, v_take);
      v_remaining := public.fn_money(v_remaining - v_take);
    end if;
  end loop;

  perform public.fn_audit('insert', 'invoices', v_invoice.id::text, null,
    to_jsonb(v_invoice) || jsonb_build_object('delivery_total', v_total,
      'advance_applied', v_total - v_remaining));
  v_result := to_jsonb(v_invoice) || jsonb_build_object(
    'delivery_total', v_total,
    'advance_applied', v_total - v_remaining,
    'remaining_amount', v_remaining
  );
  perform public.fn_remember('rpc_create_delivery_invoice', p_key, v_hash, v_result);
  return v_result;
end;
$$;

revoke all on function public.rpc_create_delivery_invoice(uuid, uuid[], date, text, text)
  from public, anon;
grant execute on function public.rpc_create_delivery_invoice(uuid, uuid[], date, text, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. إصلاح سباقات تخصيص التحصيلات. كل المسارات تقفل العميل ثم المستندات
-- المالية بترتيب ثابت؛ لا يمكن صرف نفس الدفعة مرتين أو تجاوز الفاتورة.
-- ---------------------------------------------------------------------------
create or replace function public.rpc_record_payment(
  p_customer uuid,
  p_account uuid,
  p_amount numeric,
  p_date date default current_date,
  p_receipt_no text default null,
  p_notes text default null,
  p_invoice uuid default null,
  p_method text default 'cash',
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'customer', p_customer, 'account', p_account, 'amount', p_amount,
    'date', p_date, 'receipt', p_receipt_no, 'notes', p_notes,
    'invoice', p_invoice, 'method', p_method
  ));
  v_prev jsonb;
  v_row public.customer_payments;
  v_invoice public.invoices;
  v_amount numeric(14,2) := public.fn_money(coalesce(p_amount, 0));
  v_due numeric(14,2);
  v_left numeric(14,2);
  v_take numeric(14,2);
  v_inv record;
begin
  perform public.fn_require('customer.payment.create');

  if p_customer is null or p_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer and receiving account');
  end if;
  perform 1 from public.customers where id = p_customer for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  v_prev := public.fn_replay('rpc_record_payment', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if p_date is null or p_date > current_date then
    perform public.fn_raise('E_INVALID', 'the date is required and cannot be in the future');
  end if;
  if coalesce(nullif(btrim(p_method), ''), 'cash') not in ('cash', 'cheque', 'bank_transfer') then
    perform public.fn_raise('E_INVALID', 'unknown payment method');
  end if;

  if p_invoice is not null then
    select * into v_invoice from public.invoices
     where id = p_invoice and customer_id = p_customer
     for update;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'invoice not found for this customer');
    end if;
    if v_invoice.status <> 'active' then
      perform public.fn_raise('E_ALREADY_VOID', 'that invoice is void');
    end if;

    select public.fn_money(v_invoice.subtotal
             - coalesce((select sum(pa.amount) from public.payment_allocations pa
                          join public.customer_payments cp on cp.id = pa.payment_id
                         where pa.invoice_id = p_invoice and cp.status = 'active'), 0)
             - coalesce((select sum(cn.amount) from public.credit_notes cn
                          where cn.invoice_id = p_invoice and cn.status = 'active'), 0))
      into v_due;
    if v_amount > v_due then
      perform public.fn_raise('E_OVERPAY', 'the payment exceeds the invoice balance (' || v_due || ')');
    end if;
  end if;

  insert into public.customer_payments
    (code, customer_id, account_id, amount, payment_date, method_code,
     reference_no, notes, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PAY'), p_customer, p_account, v_amount, p_date,
     coalesce(nullif(btrim(p_method), ''), 'cash'),
     nullif(btrim(coalesce(p_receipt_no, '')), ''),
     nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_row;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     method_code, reference_no, source_type, source_id, created_by)
  values
    (p_account, p_date, 'in', v_amount,
     'تحصيل من عميل: ' || v_row.code,
     v_row.method_code, v_row.reference_no, 'customer_payment', v_row.id, auth.uid());

  if p_invoice is not null then
    insert into public.payment_allocations(payment_id, invoice_id, amount)
    values (v_row.id, p_invoice, v_amount);
  else
    -- دفعة تحت الحساب تسدد أقدم الفواتير المفتوحة أولاً؛ وما يتبقى يظل
    -- رصيداً مقدماً غير مخصص يظهر في حساب العميل.
    v_left := v_amount;
    for v_inv in
      select i.id, i.subtotal
        from public.invoices i
       where i.customer_id = p_customer and i.status = 'active'
       order by i.invoice_date, i.created_at, i.id
       for update
    loop
      exit when v_left <= 0;
      select public.fn_money(v_inv.subtotal
               - coalesce((select sum(pa.amount) from public.payment_allocations pa
                            join public.customer_payments cp on cp.id = pa.payment_id
                           where pa.invoice_id = v_inv.id and cp.status = 'active'), 0)
               - coalesce((select sum(cn.amount) from public.credit_notes cn
                            where cn.invoice_id = v_inv.id and cn.status = 'active'), 0))
        into v_due;
      v_take := least(v_left, greatest(coalesce(v_due, 0), 0));
      if v_take > 0 then
        insert into public.payment_allocations(payment_id, invoice_id, amount)
        values (v_row.id, v_inv.id, v_take);
        v_left := public.fn_money(v_left - v_take);
      end if;
    end loop;
  end if;

  perform public.fn_audit('insert', 'customer_payments', v_row.id::text, null, to_jsonb(v_row));
  v_prev := to_jsonb(v_row);
  perform public.fn_remember('rpc_record_payment', p_key, v_hash, v_prev);
  return v_prev;
end;
$$;

revoke all on function public.rpc_record_payment(uuid, uuid, numeric, date, text, text, uuid, text, text)
  from public, anon;
grant execute on function public.rpc_record_payment(uuid, uuid, numeric, date, text, text, uuid, text, text)
  to authenticated, service_role;

create or replace function public.rpc_allocate_payment(
  p_payment uuid,
  p_invoice uuid,
  p_amount numeric,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'payment', p_payment, 'invoice', p_invoice, 'amount', p_amount
  ));
  v_prev jsonb;
  v_pay public.customer_payments;
  v_invoice public.invoices;
  v_customer uuid;
  v_amount numeric(14,2) := public.fn_money(coalesce(p_amount, 0));
  v_free numeric(14,2);
  v_due numeric(14,2);
  v_row public.payment_allocations;
begin
  perform public.fn_require('customer.payment.allocate');

  select customer_id into v_customer
    from public.customer_payments where id = p_payment;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'payment not found'); end if;
  perform 1 from public.customers where id = v_customer for update;

  v_prev := public.fn_replay('rpc_allocate_payment', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;
  if v_amount <= 0 then perform public.fn_raise('E_INVALID', 'amount must be greater than zero'); end if;

  select * into v_pay from public.customer_payments where id = p_payment for update;
  if v_pay.status <> 'active' then perform public.fn_raise('E_ALREADY_VOID', 'that payment is void'); end if;

  select * into v_invoice from public.invoices where id = p_invoice for update;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'invoice not found'); end if;
  if v_invoice.status <> 'active' then perform public.fn_raise('E_ALREADY_VOID', 'that invoice is void'); end if;
  if v_invoice.customer_id <> v_pay.customer_id then
    perform public.fn_raise('E_INVALID', 'the invoice and the payment belong to different customers');
  end if;

  select public.fn_money(v_pay.amount - coalesce(sum(a.amount), 0))
    into v_free from public.payment_allocations a where a.payment_id = p_payment;
  v_free := coalesce(v_free, public.fn_money(v_pay.amount));
  if v_amount > v_free then
    perform public.fn_raise('E_INVALID', 'only ' || v_free || ' of that payment is still unallocated');
  end if;

  select public.fn_money(v_invoice.subtotal
      - coalesce((select sum(pa.amount) from public.payment_allocations pa
                   join public.customer_payments cp on cp.id = pa.payment_id
                  where pa.invoice_id = p_invoice and cp.status = 'active'), 0)
      - coalesce((select sum(cn.amount) from public.credit_notes cn
                   where cn.invoice_id = p_invoice and cn.status = 'active'), 0))
    into v_due;
  if v_amount > v_due then
    perform public.fn_raise('E_INVALID', 'only ' || v_due || ' is still due on that invoice');
  end if;

  insert into public.payment_allocations(payment_id, invoice_id, amount)
  values (p_payment, p_invoice, v_amount)
  on conflict (payment_id, invoice_id) do update
    set amount = public.payment_allocations.amount + excluded.amount
  returning * into v_row;
  perform public.fn_audit('insert', 'payment_allocations', v_row.id::text, null, to_jsonb(v_row));
  v_prev := to_jsonb(v_row);
  perform public.fn_remember('rpc_allocate_payment', p_key, v_hash, v_prev);
  return v_prev;
end;
$$;

revoke all on function public.rpc_allocate_payment(uuid, uuid, numeric, text) from public, anon;
grant execute on function public.rpc_allocate_payment(uuid, uuid, numeric, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 7. إلغاء الفاتورة يقفلها قبل فحص التخصيصات، لمنع سباق الإلغاء مع التحصيل.
-- ---------------------------------------------------------------------------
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

  update public.invoices set status = 'void', void_reason = btrim(p_reason)
   where id = p_id returning * into v_new;
  perform public.fn_audit('void', 'invoices', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  perform public.fn_remember('rpc_void_invoice', p_key, v_hash, to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

revoke all on function public.rpc_void_invoice(uuid, text, text) from public, anon;
grant execute on function public.rpc_void_invoice(uuid, text, text) to authenticated, service_role;


-- Views and financial screens may read the allocation map, but only users with
-- customer financial visibility. No direct write grant is provided.
drop policy if exists invoice_delivery_lines_financial_read on public.invoice_delivery_lines;
create policy invoice_delivery_lines_financial_read on public.invoice_delivery_lines
  for select to authenticated
  using (public.has_permission('customer.financial.view'));
grant select on public.invoice_delivery_lines to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 8. كل إذن تسليم جديد يحفظ سعر القطعة في لحظة خروجه من المصنع.
-- ---------------------------------------------------------------------------
create or replace function public.rpc_create_delivery_lines(
  p_order uuid,
  p_lines jsonb,
  p_date date default null,
  p_notes text default null,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_order public.production_orders;
  v_row public.deliveries;
  v_line record;
  v_finished integer;
  v_delivered integer;
  v_stock_returned integer;
  v_total integer := 0;
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'order', p_order, 'lines', p_lines, 'date', p_date, 'notes', p_notes
  ));
  v_prev jsonb;
  v_result jsonb;
begin
  perform public.fn_require('production.delivery.create');

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    perform public.fn_raise('E_REQUIRED', 'enter at least one delivery line');
  end if;

  select * into v_order from public.production_orders
   where id = p_order for update;
  if not found then perform public.fn_raise('E_NOT_FOUND', 'order not found'); end if;

  v_prev := public.fn_replay('rpc_create_delivery_lines', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  if exists (
    select 1 from public.deliveries d
    join public.delivery_lines dl on dl.delivery_id = d.id
    where d.order_id = p_order and dl.legacy_unallocated
  ) then
    perform public.fn_raise('E_LEGACY_DELIVERY_UNALLOCATED',
      'allocate the old delivery documents by colour and size before creating another delivery');
  end if;

  if exists (
    select 1 from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
    where coalesce(btrim(size), '') = '' or coalesce(quantity, 0) <= 0
  ) then
    perform public.fn_raise('E_INVALID', 'each line needs a size and a positive quantity');
  end if;

  if exists (
    select 1 from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
    group by coalesce(colour, ''), size having count(*) > 1
  ) then
    perform public.fn_raise('E_DUPLICATE', 'combine duplicate colour/size lines');
  end if;

  for v_line in
    select coalesce(x.colour, '') as color, x.size, x.quantity
    from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer)
  loop
    select coalesce(sum(wr.accepted), 0)::integer into v_finished
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles b on b.id = wa.bundle_id
    join public.production_order_stages st
      on st.order_id = b.order_id and st.stage_code = wa.stage_code
    where b.order_id = p_order
      and coalesce(b.color, '') = v_line.color
      and coalesce(b.size, '') = v_line.size
      and st.seq = (select max(seq) from public.production_order_stages where order_id = p_order);

    select coalesce(sum(dl.quantity), 0)::integer into v_delivered
    from public.delivery_lines dl
    join public.deliveries d on d.id = dl.delivery_id
    where d.order_id = p_order and not dl.legacy_unallocated
      and dl.color = v_line.color and dl.size = v_line.size;

    select coalesce(sum(rl.quantity), 0)::integer into v_stock_returned
    from public.customer_returns cr
    join public.customer_return_lines rl on rl.return_id = cr.id
    where cr.order_id = p_order and cr.status = 'active'
      and rl.disposition = 'stock'
      and rl.color = v_line.color and rl.size = v_line.size;

    if v_delivered + v_line.quantity > v_finished + v_stock_returned then
      perform public.fn_raise('E_INVALID',
        'delivery quantity exceeds the ready balance for colour/size ' ||
        v_line.color || '/' || v_line.size);
    end if;
    v_total := v_total + v_line.quantity;
  end loop;

  insert into public.deliveries
    (order_id, code, quantity, delivery_date, unit_price, notes, created_by)
  values
    (p_order, public.fn_next_code('DLV'), v_total, coalesce(p_date, current_date),
     v_order.unit_price, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  returning * into v_row;

  insert into public.delivery_lines (delivery_id, color, size, quantity)
  select v_row.id, coalesce(x.colour, ''), x.size, x.quantity
  from jsonb_to_recordset(p_lines) as x(colour text, size text, quantity integer);

  v_result := to_jsonb(v_row) || jsonb_build_object('lines', p_lines);
  perform public.fn_audit('insert', 'deliveries', v_row.id::text, null, v_result);
  perform public.fn_remember('rpc_create_delivery_lines', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

revoke execute on function public.rpc_create_delivery_lines(uuid, jsonb, date, text, text)
  from public, anon;
grant execute on function public.rpc_create_delivery_lines(uuid, jsonb, date, text, text)
  to authenticated, service_role;


-- ---------------------------------------------------------------------------
-- 9. تكلفة الأمر تعرض المفوتر من روابط التسليم، وتستخدم سعر التسليم التاريخي
-- للإيراد الفعلي. الفواتير القديمة ذات order_id تظل مدعومة.
-- ---------------------------------------------------------------------------
create or replace function public.fn_order_costs(p_from date, p_to date)
returns table(
  order_id uuid, code text, customer text, status text, final boolean,
  ordered integer, finished integer, delivered integer, returned integer,
  unit_price numeric, materials numeric, wages numeric, shipping numeric,
  direct_expenses numeric, overhead numeric, total_cost numeric,
  expected_revenue numeric, actual_revenue numeric, expected_profit numeric,
  actual_profit numeric, cost_per_piece numeric, invoiced numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
begin
  if not public.has_permission('account.view')
     and not public.has_permission('reports.view') then
    perform public.fn_raise('E_FORBIDDEN', 'costing requires account.view or reports.view');
  end if;

  return query
  with base as (
    select o.id, o.code, o.status, o.quantity, o.unit_price, o.order_date,
           c.name as customer_name
      from public.production_orders o
      join public.customers c on c.id = o.customer_id
     where o.status <> 'cancelled'
       and o.order_date between p_from and p_to
  ),
  fin as (
    select b.id,
           coalesce((select sum(wr.accepted)
                       from public.work_receipts wr
                       join public.work_assignments wa on wa.id = wr.assignment_id
                       join public.bundles bu on bu.id = wa.bundle_id
                       join public.production_order_stages st
                         on st.order_id = bu.order_id and st.stage_code = wa.stage_code
                      where bu.order_id = b.id
                        and st.seq = (select max(st2.seq) from public.production_order_stages st2
                                       where st2.order_id = b.id)), 0)::integer as finished,
           coalesce((select sum(d.quantity) from public.deliveries d
                      where d.order_id = b.id), 0)::integer as delivered,
           coalesce((select sum(rl.quantity)
                       from public.customer_returns cr
                       join public.customer_return_lines rl on rl.return_id = cr.id
                      where cr.order_id = b.id and cr.status = 'active'), 0)::integer as returned
      from base b
  ),
  delivery_revenue as (
    select d.order_id,
           coalesce(sum(d.quantity * d.unit_price), 0) as gross,
           coalesce(sum(coalesce(ret.returned_qty, 0) * d.unit_price), 0) as returned_value
      from public.deliveries d
      left join (
        select cr.delivery_id, sum(rl.quantity)::integer as returned_qty
          from public.customer_returns cr
          join public.customer_return_lines rl on rl.return_id = cr.id
         where cr.status = 'active'
         group by cr.delivery_id
      ) ret on ret.delivery_id = d.id
     group by d.order_id
  ),
  finished_by_month as (
    select bu.order_id, date_trunc('month', wr.receipt_date)::date as month,
           sum(wr.accepted)::numeric as finished
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles bu on bu.id = wa.bundle_id
      join public.production_order_stages st
        on st.order_id = bu.order_id and st.stage_code = wa.stage_code
     where wr.accepted > 0
       and st.seq = (select max(st2.seq) from public.production_order_stages st2
                      where st2.order_id = bu.order_id)
     group by bu.order_id, date_trunc('month', wr.receipt_date)::date
  ),
  factory_finished_by_month as (
    select fm.month, sum(fm.finished) as total_finished
      from finished_by_month fm
     group by fm.month
  ),
  monthly_overhead as (
    select date_trunc('month', e.expense_date)::date as month,
           coalesce(sum(e.amount), 0) as total
      from public.expenses e
      join public.expense_categories ec on ec.id = e.category_id
     where e.production_order_id is null
       and e.status = 'active'
       and ec.is_overhead is true
     group by date_trunc('month', e.expense_date)::date
  ),
  overhead as (
    select fm.order_id,
           coalesce(sum(mo.total * fm.finished / nullif(ff.total_finished, 0)), 0) as total
      from finished_by_month fm
      join factory_finished_by_month ff on ff.month = fm.month
      join monthly_overhead mo on mo.month = fm.month
     group by fm.order_id
  ),
  wages as (
    select bu.order_id, coalesce(sum(wr.amount), 0) as total
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles bu on bu.id = wa.bundle_id
     group by bu.order_id
  ),
  mats as (
    select t.production_order_id as order_id,
           coalesce(sum(t.quantity * coalesce(t.unit_cost, 0)), 0) as total
      from public.inventory_transactions t
     where t.production_order_id is not null
       and t.ownership = 'factory'
       and t.direction = 'out'
     group by t.production_order_id
  ),
  direct as (
    select e.production_order_id as order_id, coalesce(sum(e.amount), 0) as total
      from public.expenses e
     where e.production_order_id is not null and e.status = 'active'
     group by e.production_order_id
  ),
  ship as (
    select p.production_order_id as order_id, coalesce(sum(p.shipping), 0) as total
      from public.purchases p
     where p.production_order_id is not null and p.status = 'active'
     group by p.production_order_id
  ),
  inv_parts as (
    -- Legacy invoices with no delivery mapping retain their old order link.
    select i.order_id, sum(i.subtotal) as total
      from public.invoices i
     where i.status = 'active' and i.order_id is not null
       and not exists (select 1 from public.invoice_delivery_lines idl where idl.invoice_id = i.id)
     group by i.order_id
    union all
    -- New invoices are attributed from the exact delivery lines they document.
    select d.order_id, sum(idl.quantity * idl.unit_price) as total
      from public.invoice_delivery_lines idl
      join public.invoices i on i.id = idl.invoice_id and i.status = 'active'
      join public.delivery_lines dl on dl.id = idl.delivery_line_id
      join public.deliveries d on d.id = dl.delivery_id
     group by d.order_id
  ),
  inv as (
    select parts.order_id, sum(parts.total) as total
      from inv_parts parts
     group by parts.order_id
  )
  select b.id, b.code, b.customer_name, b.status,
         b.status = 'completed' as final,
         b.quantity as ordered,
         f.finished,
         f.delivered,
         f.returned,
         b.unit_price,
         public.fn_money(coalesce(m.total, 0)) as materials,
         public.fn_money(coalesce(w.total, 0)) as wages,
         public.fn_money(coalesce(s.total, 0)) as shipping,
         public.fn_money(coalesce(d.total, 0)) as direct_expenses,
         public.fn_money(coalesce(ov.total, 0)) as overhead,
         public.fn_money(coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
           + coalesce(d.total,0) + coalesce(ov.total,0)) as total_cost,
         public.fn_money(b.quantity * b.unit_price) as expected_revenue,
         public.fn_money(greatest(coalesce(dr.gross,0) - coalesce(dr.returned_value,0), 0)) as actual_revenue,
         public.fn_money(b.quantity * b.unit_price - (coalesce(m.total,0) + coalesce(w.total,0)
           + coalesce(s.total,0) + coalesce(d.total,0) + coalesce(ov.total,0))) as expected_profit,
         public.fn_money(greatest(coalesce(dr.gross,0) - coalesce(dr.returned_value,0), 0)
           - (coalesce(m.total,0) + coalesce(w.total,0) + coalesce(s.total,0)
              + coalesce(d.total,0) + coalesce(ov.total,0))) as actual_profit,
         case when f.finished > 0 then round((coalesce(m.total,0) + coalesce(w.total,0)
           + coalesce(s.total,0) + coalesce(d.total,0) + coalesce(ov.total,0)) / f.finished, 2) end as cost_per_piece,
         public.fn_money(coalesce(v.total, 0)) as invoiced
    from base b
    join fin f on f.id = b.id
    left join delivery_revenue dr on dr.order_id = b.id
    left join wages w on w.order_id = b.id
    left join mats m on m.order_id = b.id
    left join direct d on d.order_id = b.id
    left join ship s on s.order_id = b.id
    left join overhead ov on ov.order_id = b.id
    left join inv v on v.order_id = b.id
   order by b.code;
end;
$function$;

grant execute on function public.fn_order_costs(date, date) to authenticated;

commit;
