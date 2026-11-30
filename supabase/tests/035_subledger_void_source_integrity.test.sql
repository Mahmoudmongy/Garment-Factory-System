-- 0100 — invoice credits and source cash movement integrity for linked payouts.
begin;
select plan(15);

insert into public.financial_accounts
  (id,code,name,account_type,opening_balance,allow_negative,is_active)
values
  ('99100000-0000-0000-0000-000000000099',
   'TST-SVI-99','Subledger void integrity test','cash',0,false,true);

insert into public.customers(id,code,name)
values ('99100000-0000-0000-0000-000000000098','TST-SVI-CUS','عميل اختبار تكامل الدفاتر');
insert into public.invoices(id,code,customer_id,invoice_date,subtotal,notes,created_by)
values ('99100000-0000-0000-0000-000000000097','TST-SVI-INV',
        '99100000-0000-0000-0000-000000000098',current_date,100,'فاتورة قديمة', 
        '11111111-1111-1111-1111-111111111111');

insert into public.suppliers(id,code,name)
values ('99100000-0000-0000-0000-000000000096','TST-SVI-SUP','مورد اختبار تكامل الدفاتر');
insert into public.employees(id,code,full_name,status)
values ('99100000-0000-0000-0000-000000000095','TST-SVI-WRK','عامل اختبار تكامل الدفاتر','active');

set local request.jwt.claims =
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select lives_ok(
  $$ select public.rpc_create_credit_note(
    '99100000-0000-0000-0000-000000000098',25,'تخفيض معتمد',
    '99100000-0000-0000-0000-000000000097',current_date,'svi-credit-note-1') $$,
  'a legacy invoice can receive a linked credit note');

select throws_ok(
  $$ select public.rpc_void_invoice(
    '99100000-0000-0000-0000-000000000097',
    'إلغاء الفاتورة مع إشعار نشط','svi-invoice-void-blocked') $$,
  'P0001','void the active credit note(s) before voiding this legacy invoice',
  'a legacy invoice with an active credit note cannot be voided alone');

select is(
  (select status from public.invoices where id='99100000-0000-0000-0000-000000000097'),
  'active','the blocked invoice remains active');

select lives_ok(
  $$ select public.rpc_void_credit_note(
    (select id from public.credit_notes where idempotency_key='svi-credit-note-1'),
    'إلغاء الإشعار بعد المراجعة','svi-credit-note-void') $$,
  'the linked credit note can be voided explicitly');

select lives_ok(
  $$ select public.rpc_void_invoice(
    '99100000-0000-0000-0000-000000000097',
    'إلغاء الفاتورة بعد عكس الإشعار','svi-invoice-void-success') $$,
  'the legacy invoice can be voided after its credit note is void');

select is(
  (select status from public.invoices where id='99100000-0000-0000-0000-000000000097'),
  'void','the invoice is retained with void status');

select is(
  (select round(ledger_balance,2)::text from public.v_customer_balances
    where customer_id='99100000-0000-0000-0000-000000000098'),
  '0.00','voiding both documents leaves no orphan customer credit');

insert into public.supplier_payments
  (id,code,supplier_id,account_id,payment_date,amount,created_by)
values
  ('99100000-0000-0000-0000-000000000094','TST-SVI-SP',
   '99100000-0000-0000-0000-000000000096',
   '99100000-0000-0000-0000-000000000099',
   current_date,30,'11111111-1111-1111-1111-111111111111');

insert into public.financial_transactions
  (account_id,transaction_date,direction,amount,description,source_type,source_id,created_by)
values
  ('99100000-0000-0000-0000-000000000099',current_date,'out',30,'supplier source one','supplier_payment',
   '99100000-0000-0000-0000-000000000094','11111111-1111-1111-1111-111111111111'),
  ('99100000-0000-0000-0000-000000000099',current_date,'out',30,'supplier source duplicate','supplier_payment',
   '99100000-0000-0000-0000-000000000094','11111111-1111-1111-1111-111111111111');

select throws_ok(
  $$ select public.rpc_void_supplier_payment(
    '99100000-0000-0000-0000-000000000094','إلغاء دفعة ذات حركات مكررة','svi-supplier-void') $$,
  'P0001','the original cash movement is duplicated for this supplier payment',
  'supplier payment with duplicate source movements is rejected');

select is(
  (select status from public.supplier_payments where id='99100000-0000-0000-0000-000000000094'),
  'active','duplicate supplier source leaves payment active');

select is(
  (select count(*)::integer from public.financial_transactions
    where reverses_id in (select id from public.financial_transactions
      where source_type='supplier_payment' and source_id='99100000-0000-0000-0000-000000000094')),
  0,'duplicate supplier source creates no partial reversal');

insert into public.worker_payments
  (id,code,employee_id,account_id,amount,payment_date,created_by)
values
  ('99100000-0000-0000-0000-000000000093','TST-SVI-WP',
   '99100000-0000-0000-0000-000000000095',
   '99100000-0000-0000-0000-000000000099',
   40,current_date,'11111111-1111-1111-1111-111111111111');

insert into public.financial_transactions
  (account_id,transaction_date,direction,amount,description,source_type,source_id,created_by)
values
  ('99100000-0000-0000-0000-000000000099',current_date,'out',40,'worker source one','worker_payment',
   '99100000-0000-0000-0000-000000000093','11111111-1111-1111-1111-111111111111'),
  ('99100000-0000-0000-0000-000000000099',current_date,'out',40,'worker source duplicate','worker_payment',
   '99100000-0000-0000-0000-000000000093','11111111-1111-1111-1111-111111111111');

select throws_ok(
  $$ select public.rpc_void_worker_payment(
    '99100000-0000-0000-0000-000000000093','إلغاء دفعة عامل ذات حركات مكررة','svi-worker-void') $$,
  'P0001','the original cash movement is duplicated for this worker payment',
  'worker payment with duplicate source movements is rejected');

select is(
  (select status from public.worker_payments where id='99100000-0000-0000-0000-000000000093'),
  'active','duplicate worker source leaves payment active');

select is(
  (select count(*)::integer from public.financial_transactions
    where reverses_id in (select id from public.financial_transactions
      where source_type='worker_payment' and source_id='99100000-0000-0000-0000-000000000093')),
  0,'duplicate worker source creates no partial reversal');

insert into public.worker_payments
  (id,code,employee_id,account_id,amount,payment_date,created_by)
values
  ('99100000-0000-0000-0000-000000000092','TST-SVI-WP-MISSING',
   '99100000-0000-0000-0000-000000000095',
   '99100000-0000-0000-0000-000000000099',
   20,current_date,'11111111-1111-1111-1111-111111111111');

select throws_ok(
  $$ select public.rpc_void_worker_payment(
    '99100000-0000-0000-0000-000000000092','إلغاء دفعة بلا حركة أصلية','svi-worker-missing') $$,
  'P0001','the original cash movement for this worker payment was not found',
  'worker payment without a source cash movement cannot be voided');

select is(
  (select status from public.worker_payments where id='99100000-0000-0000-0000-000000000092'),
  'active','missing worker source leaves payment active');

select * from finish();
rollback;
