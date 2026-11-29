-- Customer delivery receivables: delivery creates debt; invoice documents it.
begin;
select plan(19);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

delete from public.invoice_delivery_lines
 where invoice_id in (select id from public.invoices where customer_id='29500000-0000-0000-0000-000000000001');
delete from public.payment_allocations
 where payment_id in (select id from public.customer_payments where customer_id='29500000-0000-0000-0000-000000000001')
    or invoice_id in (select id from public.invoices where customer_id='29500000-0000-0000-0000-000000000001');
delete from public.credit_notes where customer_id='29500000-0000-0000-0000-000000000001';
delete from public.customer_payments where customer_id='29500000-0000-0000-0000-000000000001';
delete from public.invoices where customer_id='29500000-0000-0000-0000-000000000001';
delete from public.delivery_lines
 where delivery_id in (select id from public.deliveries where order_id='39500000-0000-0000-0000-000000000001');
delete from public.deliveries where order_id='39500000-0000-0000-0000-000000000001';
delete from public.production_orders where id='39500000-0000-0000-0000-000000000001';
delete from public.customers where id='29500000-0000-0000-0000-000000000001';
delete from public.rpc_idempotency where fn='rpc_create_delivery_invoice' and key like 'delivery-invoice-test-%';

insert into public.customers(id,code,name)
values ('29500000-0000-0000-0000-000000000001','TSTDLV1','عميل تسليمات')
on conflict (id) do nothing;

insert into public.production_orders(id,code,customer_id,model,unit_price,quantity,order_date)
values ('39500000-0000-0000-0000-000000000001','TSTDLVPO1',
        '29500000-0000-0000-0000-000000000001','موديل تسليم',130,100,current_date)
on conflict (id) do nothing;

insert into public.deliveries(id,order_id,code,quantity,delivery_date,unit_price)
values ('49500000-0000-0000-0000-000000000001',
        '39500000-0000-0000-0000-000000000001','TSTDLV0001',80,current_date,130)
on conflict (id) do nothing;

insert into public.delivery_lines(id,delivery_id,color,size,quantity)
values ('59500000-0000-0000-0000-000000000001',
        '49500000-0000-0000-0000-000000000001','كحلي','L',80)
on conflict (id) do nothing;

-- Delivery alone creates 80 × 130 = 10,400 due before any invoice exists.
select is(
  (select round(outstanding_balance,2)::text from public.v_customer_balances
    where customer_id='29500000-0000-0000-0000-000000000001'),
  '10400.00',
  'the delivery creates the customer receivable before invoicing');

-- A payment received before the invoice is an advance and reduces the balance.
select lives_ok(
  $$ select public.rpc_record_payment(
    '29500000-0000-0000-0000-000000000001',
    (select id from public.financial_accounts order by code limit 1),
    5000,current_date,'TST-ADV-1','دفعة تحت الحساب',null,'cash','delivery-invoice-test-advance') $$,
  'an advance payment can be recorded before the invoice');

select is(
  (select round(outstanding_balance,2)::text from public.v_customer_balances
    where customer_id='29500000-0000-0000-0000-000000000001'),
  '5400.00',
  'an unallocated advance reduces the customer balance immediately');

-- Invoice total is derived from delivery rows; no amount is accepted from UI.
select lives_ok(
  $$ select public.rpc_create_delivery_invoice(
    '29500000-0000-0000-0000-000000000001',
    array['49500000-0000-0000-0000-000000000001']::uuid[],
    current_date,'فاتورة تسليم أول','delivery-invoice-test-1') $$,
  'an invoice can document the selected delivery');

select is(
  (select subtotal::text from public.invoices
    where customer_id='29500000-0000-0000-0000-000000000001'
      and notes='فاتورة تسليم أول'),
  '10400.00',
  'invoice subtotal equals the actual delivered quantity times its delivery price');

select is(
  (select count(*)::text from public.invoice_delivery_lines idl
    join public.invoices i on i.id=idl.invoice_id
    where i.customer_id='29500000-0000-0000-0000-000000000001'),
  '1',
  'invoice keeps a traceable link to its delivery line');

select is(
  (select round(ledger_balance,2)::text from public.v_customer_balances
    where customer_id='29500000-0000-0000-0000-000000000001'),
  '10400.00',
  'issuing the invoice does not double the delivery receivable');

select is(
  (select round(paid_amount,2)::text from public.v_ui_invoice_status
    where id=(select id from public.invoices where notes='فاتورة تسليم أول')),
  '5000.00',
  'the advance is automatically displayed as paid on the invoice');

select is(
  (select round(remaining_amount,2)::text from public.v_ui_invoice_status
    where id=(select id from public.invoices where notes='فاتورة تسليم أول')),
  '5400.00',
  'the invoice displays the remaining amount after the advance');

select is(
  (select available_quantity::text from public.v_ui_customer_deliveries
    where id='49500000-0000-0000-0000-000000000001'),
  '0',
  'a fully invoiced delivery is no longer available for another invoice');

select throws_ok(
  $$ select public.rpc_create_delivery_invoice(
    '29500000-0000-0000-0000-000000000001',
    array['49500000-0000-0000-0000-000000000001']::uuid[],
    current_date,'تكرار','delivery-invoice-test-duplicate') $$,
  'P0001', null,
  'the same delivered quantity cannot be invoiced twice');

-- A later receipt is allocated to the invoice and lowers the overall balance.
select lives_ok(
  $$ select public.rpc_record_payment(
    '29500000-0000-0000-0000-000000000001',
    (select id from public.financial_accounts order by code limit 1),
    1000,current_date,'TST-ADV-2','دفعة تحت الحساب بعد الفاتورة',null,'cash','delivery-invoice-test-after') $$,
  'a later under-account receipt is allocated to the open invoice');

select is(
  (select round(outstanding_balance,2)::text from public.v_customer_balances
    where customer_id='29500000-0000-0000-0000-000000000001'),
  '4400.00',
  'the later payment reduces the customer balance');

select is(
  (select round(remaining_amount,2)::text from public.v_ui_invoice_status
    where id=(select id from public.invoices where notes='فاتورة تسليم أول')),
  '4400.00',
  'the invoice remaining amount follows subsequent receipts');

select throws_ok(
  format($$ select public.rpc_record_payment(
    '29500000-0000-0000-0000-000000000001',
    (select id from public.financial_accounts order by code limit 1),
    5000,current_date,'TST-OVER','زيادة',%L,'cash','delivery-invoice-test-over') $$,
    (select id from public.invoices where notes='فاتورة تسليم أول')),
  'P0001', null,
  'a payment directly allocated to an invoice cannot exceed its remaining amount');

-- A later change to the production order price cannot rewrite the old delivery.
update public.production_orders set unit_price=999
 where id='39500000-0000-0000-0000-000000000001';

select is(
  (select round(sum(quantity * unit_price),2)::text from public.deliveries
    where id='49500000-0000-0000-0000-000000000001'),
  '10400.00',
  'the delivery price is a historical snapshot');

select '999|' || d.quantity::text || '|' || d.unit_price::text || '|' ||
       b.invoiced_total::text || '|' || b.payments_total::text || '|' || b.outstanding_balance::text
  from public.deliveries d
  join public.v_customer_balances b on b.customer_id='29500000-0000-0000-0000-000000000001'
 where d.id='49500000-0000-0000-0000-000000000001';

select is(
  (select round(outstanding_balance,2)::text from public.v_customer_balances
    where customer_id='29500000-0000-0000-0000-000000000001'),
  '4400.00',
  'changing the order price does not rewrite the customer balance');


select is(
  (select round(invoiced,2)::text from public.fn_order_costs(current_date,current_date)
    where order_id='39500000-0000-0000-0000-000000000001'),
  '10400.00',
  'order costing attributes the delivery invoice to its production order');

select is(
  (select round(actual_revenue,2)::text from public.fn_order_costs(current_date,current_date)
    where order_id='39500000-0000-0000-0000-000000000001'),
  '10400.00',
  'actual revenue uses the delivery price snapshot rather than the edited order price');

select n::text || '|' || coalesce(label,'') || '|' || coalesce(detail,'') from tap.results where not ok;
select * from finish();
rollback;
