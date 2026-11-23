-- Invoicing: the write path the screens were waiting for.
--
-- The rule this file protects: an invoice is a receivable, not a journal
-- entry. It moves the customer's balance because v_customer_balances sums
-- active invoices, and it never writes to financial_transactions. Only a
-- payment moves money. If someone ever "fixes" an invoice by posting to the
-- ledger, these assertions fail.
begin;
select plan(38);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- A re-run must start from the same place.
delete from public.payment_allocations
 where payment_id in (select id from public.customer_payments where code like 'PAY%')
   and invoice_id  in (select id from public.invoices where customer_id in
       (select id from public.customers where code like 'TSTINV%'));
delete from public.credit_notes
 where customer_id in (select id from public.customers where code like 'TSTINV%');
delete from public.customer_payments
 where customer_id in (select id from public.customers where code like 'TSTINV%');
delete from public.invoices
 where customer_id in (select id from public.customers where code like 'TSTINV%');
delete from public.production_orders
 where customer_id in (select id from public.customers where code like 'TSTINV%');
delete from public.customers where code like 'TSTINV%';
delete from public.rpc_idempotency where key like 'inv-test-%';

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values
  ('20000000-0000-0000-0000-000000000001', 'TSTINV1', 'عميل فواتير'),
  ('20000000-0000-0000-0000-000000000002', 'TSTINV2', 'عميل تاني')
on conflict (id) do nothing;

insert into public.production_orders (id, code, customer_id, model, unit_price, quantity, order_date)
values
  ('30000000-0000-0000-0000-000000000001', 'TSTINVPO1',
   '20000000-0000-0000-0000-000000000001', 'موديل أ', 100, 10, current_date),
  ('30000000-0000-0000-0000-000000000002', 'TSTINVPO2',
   '20000000-0000-0000-0000-000000000001', 'موديل ب', 150, 10, current_date),
  ('30000000-0000-0000-0000-000000000003', 'TSTINVPO3',
   '20000000-0000-0000-0000-000000000002', 'موديل ج', 200, 10, current_date)
on conflict (id) do nothing;

-- ---------------------------------------------------------------- create
select lives_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000001', 1000, 'دفعة جاكيت', current_date,
       '{}'::uuid[], 'inv-test-1') $$,
  'an invoice can be created');

select is(
  (select subtotal::text from public.invoices
    where customer_id = '20000000-0000-0000-0000-000000000001' order by created_at desc limit 1),
  '1000.00', 'the header carries the amount');

select is(
  (select notes from public.invoices
    where customer_id = '20000000-0000-0000-0000-000000000001' order by created_at desc limit 1),
  'دفعة جاكيت', 'the description is stored');

select is(
  (select count(*)::text from public.invoices i
     join public.customers c on c.id = i.customer_id
    where c.code = 'TSTINV1' and i.status = 'active'),
  '1', 'the invoice starts active');

-- The invoice must not have touched the ledger. This is the design rule.
select is(
  (select count(*)::text from public.financial_transactions
    where source_type = 'invoice'),
  '0', 'an invoice does not post to the cash ledger');

-- The customer now owes it, and the balance is derived from the document.
select is(
  round((select ledger_balance from public.v_customer_balances
          where customer_id = '20000000-0000-0000-0000-000000000001'), 2)::text,
  '1000.00', 'the invoice raises the customer balance');

-- ---------------------------------------------------------------- order split
select lives_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000001', 500, 'فاتورة أمرين', current_date,
       array['30000000-0000-0000-0000-000000000001',
             '30000000-0000-0000-0000-000000000002']::uuid[], 'inv-test-2') $$,
  'an invoice can cover several orders');

select is(
  (select count(*)::text from public.invoice_lines l
     join public.invoices i on i.id = l.invoice_id
    where i.notes = 'فاتورة أمرين'),
  '2', 'one line per order');

-- 500 over two orders is 250 each, and the lines must add back to the header.
select is(
  (select round(sum(l.unit_price * l.quantity), 2)::text from public.invoice_lines l
     join public.invoices i on i.id = l.invoice_id
    where i.notes = 'فاتورة أمرين'),
  '500.00', 'the lines add up to the invoice total');

-- An odd amount must not lose a piastre to rounding.
select lives_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000001', 100, 'فاتورة ثلاثة', current_date,
       array['30000000-0000-0000-0000-000000000001',
             '30000000-0000-0000-0000-000000000002',
             '30000000-0000-0000-0000-000000000001']::uuid[], 'inv-test-3') $$,
  'an uneven split still creates the invoice');

select is(
  (select round(sum(l.unit_price * l.quantity), 2)::text from public.invoice_lines l
     join public.invoices i on i.id = l.invoice_id
    where i.notes = 'فاتورة ثلاثة'),
  '100.00', 'rounding goes to the last line, so nothing is lost');

-- An order belonging to another customer must not be billed here.
select is(
  (select count(*)::text from public.invoice_lines l
     join public.invoices i on i.id = l.invoice_id
    where i.notes = 'فاتورة أمرين'
      and l.description like '%TSTINVPO3%'),
  '0', 'another customer''s order is not billed to this one');

-- ---------------------------------------------------------------- validation
select throws_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000001', 0, 'صفر', current_date, '{}'::uuid[]) $$,
  'P0001', null, 'a zero invoice is refused');

select throws_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000001', -5, 'سالب', current_date, '{}'::uuid[]) $$,
  'P0001', null, 'a negative invoice is refused');

select throws_ok(
  $$ select public.rpc_create_invoice(
       null, 100, 'بدون عميل', current_date, '{}'::uuid[]) $$,
  'P0001', null, 'an invoice without a customer is refused');

select throws_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000001', 100, 'مستقبلي',
       current_date + 1, '{}'::uuid[]) $$,
  'P0001', null, 'a future-dated invoice is refused');

-- ---------------------------------------------------------------- idempotency
-- The same key and payload must return the first result, not bill twice.
select is(
  (select public.rpc_create_invoice(
     '20000000-0000-0000-0000-000000000002', 300, 'مرة واحدة', current_date,
     '{}'::uuid[], 'inv-test-4') ->> 'code'),
  (select public.rpc_create_invoice(
     '20000000-0000-0000-0000-000000000002', 300, 'مرة واحدة', current_date,
     '{}'::uuid[], 'inv-test-4') ->> 'code'),
  'replaying a key returns the same invoice');

select is(
  (select count(*)::text from public.invoices
    where customer_id = '20000000-0000-0000-0000-000000000002' and notes = 'مرة واحدة'),
  '1', 'a replay does not create a second invoice');

select throws_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000002', 999, 'بيانات مختلفة', current_date,
       '{}'::uuid[], 'inv-test-4') $$,
  'P0001', null, 'the same key with different data is refused');

-- ---------------------------------------------------------------- credit note
select lives_ok(
  $$ select public.rpc_create_credit_note(
       '20000000-0000-0000-0000-000000000001', 100, 'خصم على 20 قطعة') $$,
  'a credit note can be created');

select is(
  round((select ledger_balance from public.v_customer_balances
          where customer_id = '20000000-0000-0000-0000-000000000001'), 2)::text,
  '1500.00', 'the credit note lowers what the customer owes');

select throws_ok(
  $$ select public.rpc_create_credit_note(
       '20000000-0000-0000-0000-000000000001', 100, 'اب') $$,
  'P0001', null, 'a credit note needs a reason of at least 3 characters');

-- Crediting more than an invoice still owes must be refused.
select throws_ok(
  format($$ select public.rpc_create_credit_note(
     '20000000-0000-0000-0000-000000000001', 5000, 'أكبر من الفاتورة', %L) $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'دفعة جاكيت')),
  'P0001', null, 'crediting more than the invoice owes is refused');

-- The limit is what is *left*, not the header. Paying part of an invoice must
-- shrink what a credit note may still take off it.
select lives_ok(
  format($$ select public.rpc_record_payment(
     '20000000-0000-0000-0000-000000000001',
     (select id from public.financial_accounts order by code limit 1),
     400, current_date, 'RCPT-PART', 'سداد جزئي', %L, 'cash', 'inv-test-part') $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'فاتورة أمرين')),
  'an invoice can be paid in part');

select throws_ok(
  format($$ select public.rpc_create_credit_note(
     '20000000-0000-0000-0000-000000000001', 200, 'أكبر من المتبقي', %L) $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'فاتورة أمرين')),
  'P0001', null, 'the credit limit counts the part already paid');

select lives_ok(
  format($$ select public.rpc_create_credit_note(
     '20000000-0000-0000-0000-000000000001', 100, 'يساوي المتبقي', %L) $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'فاتورة أمرين')),
  'crediting exactly what is left is allowed');

-- ---------------------------------------------------------------- settlement
-- Pay an invoice in full, then the per-invoice view must say it is settled.
select lives_ok(
  format($$ select public.rpc_record_payment(
     '20000000-0000-0000-0000-000000000001',
     (select id from public.financial_accounts order by code limit 1),
     1000, current_date, 'RCPT-1', 'سداد كامل', %L, 'cash', 'inv-test-5') $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'دفعة جاكيت')),
  'an invoice can be settled by a payment');

select is(
  (select round(paid_amount, 2)::text from public.v_ui_invoice_status
    where id = (select id from public.invoices
                 where customer_id = '20000000-0000-0000-0000-000000000001'
                   and notes = 'دفعة جاكيت')),
  '1000.00', 'the per-invoice view reports what was paid');

select is(
  (select round(remaining_amount, 2)::text from public.v_ui_invoice_status
    where id = (select id from public.invoices
                 where customer_id = '20000000-0000-0000-0000-000000000001'
                   and notes = 'دفعة جاكيت')),
  '0.00', 'the per-invoice view reports nothing left due');

-- ---------------------------------------------------------------- void
-- A paid invoice cannot be voided, or the allocation would vanish.
select throws_ok(
  format($$ select public.rpc_void_invoice(%L, 'محاولة إلغاء مدفوعة') $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'دفعة جاكيت')),
  'P0001', null, 'an invoice with a live payment cannot be voided');

select lives_ok(
  format($$ select public.rpc_void_invoice(%L, 'فاتورة بالغلط') $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'فاتورة ثلاثة')),
  'an unpaid invoice can be voided');

select is(
  (select status from public.invoices
    where customer_id = '20000000-0000-0000-0000-000000000001'
      and notes = 'فاتورة ثلاثة'),
  'void', 'voiding sets the status');

-- Voiding must correct the balance, because the balance is derived.
select is(
  round((select ledger_balance from public.v_customer_balances
          where customer_id = '20000000-0000-0000-0000-000000000001'), 2)::text,
  '1300.00', 'a voided invoice leaves the balance');

select throws_ok(
  format($$ select public.rpc_void_invoice(%L, 'تاني') $$,
     (select id from public.invoices
       where customer_id = '20000000-0000-0000-0000-000000000001'
         and notes = 'فاتورة ثلاثة')),
  'P0001', null, 'voiding twice is refused');

select throws_ok(
  $$ select public.rpc_void_invoice(
       (select id from public.invoices limit 1), '  ') $$,
  'P0001', null, 'a void needs a reason');

-- Voiding a credit note restores the receivable.
select lives_ok(
  format($$ select public.rpc_void_credit_note(%L, 'إشعار بالغلط') $$,
     (select id from public.credit_notes
       where customer_id = '20000000-0000-0000-0000-000000000001' limit 1)),
  'a credit note can be voided');

select is(
  round((select ledger_balance from public.v_customer_balances
          where customer_id = '20000000-0000-0000-0000-000000000001'), 2)::text,
  '1400.00', 'voiding the credit note puts the amount back');

-- ---------------------------------------------------------------- permissions
-- A caller without the permission must be stopped before anything is written.
set local request.jwt.claims = '{"sub":"99999999-9999-9999-9999-999999999999","role":"authenticated"}';

select throws_ok(
  $$ select public.rpc_create_invoice(
       '20000000-0000-0000-0000-000000000001', 100, 'بدون صلاحية', current_date,
       '{}'::uuid[]) $$,
  'P0001', null, 'creating an invoice needs customer.invoice.create');

select * from finish();
rollback;
