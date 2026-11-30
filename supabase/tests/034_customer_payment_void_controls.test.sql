-- 0099 — incoming-cash reversals must respect available funds and source integrity.
begin;
select plan(21);

insert into public.financial_accounts
  (id, code, name, account_type, opening_balance, allow_negative, is_active)
values
  ('99000000-0000-0000-0000-000000000099',
   'TST-CPV-99', 'Customer payment void test', 'cash', 0, false, true);

insert into public.customers (id, code, name)
values ('99000000-0000-0000-0000-000000000098',
        'TST-CPV-CUS', 'عميل اختبار عكس التحصيل');

set local request.jwt.claims =
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select lives_ok(
  $$ select public.rpc_record_payment(
    '99000000-0000-0000-0000-000000000098',
    '99000000-0000-0000-0000-000000000099',
    100, current_date, 'CPV-RECEIPT-1', 'إيصال اختبار', null, 'cash', 'cpv-receipt-1') $$,
  'customer receipt creates its source cash inflow');

select is(
  (select round(current_balance,2)::text from public.v_account_balances
    where account_id='99000000-0000-0000-0000-000000000099'),
  '100.00', 'the receipt increases the selected account by 100');

select lives_ok(
  $$ select public.rpc_post_manual_transaction(
    '99000000-0000-0000-0000-000000000099',
    'out', 90, current_date, 'صرف من رصيد إيصال الاختبار', 'cpv-spend-1') $$,
  'a valid withdrawal can spend most of the receipt');

select throws_ok(
  $$ select public.rpc_void_payment(
    (select id from public.customer_payments where reference_no='CPV-RECEIPT-1'),
    'إلغاء بعد استخدام النقدية', 'cpv-void-insufficient') $$,
  'P0001', 'the account balance is not enough',
  'voiding a receipt is blocked when its cash has already been spent');

select is(
  (select status from public.customer_payments where reference_no='CPV-RECEIPT-1'),
  'active', 'failed receipt void leaves the customer payment active');

select is(
  (select count(*)::integer from public.financial_transactions
    where source_type='customer_payment' and source_id=(
      select id from public.customer_payments where reference_no='CPV-RECEIPT-1')
      and reverses_id is not null),
  0, 'failed receipt void creates no reversal movement');

select is(
  (select round(current_balance,2)::text from public.v_account_balances
    where account_id='99000000-0000-0000-0000-000000000099'),
  '10.00', 'failed receipt void leaves the cash balance unchanged');

select lives_ok(
  $$ select public.rpc_post_manual_transaction(
    '99000000-0000-0000-0000-000000000099',
    'in', 100, current_date, 'إيداع اختبار', 'cpv-manual-in-1') $$,
  'a manual cash inflow can be posted');

select lives_ok(
  $$ select public.rpc_post_manual_transaction(
    '99000000-0000-0000-0000-000000000099',
    'out', 100, current_date, 'صرف آخر من الحساب', 'cpv-spend-2') $$,
  'the manual inflow can subsequently be spent');

select throws_ok(
  $$ select public.rpc_reverse_financial_transaction(
    (select id from public.financial_transactions where idempotency_key='cpv-manual-in-1'),
    'عكس إيداع تم إنفاقه', 'cpv-manual-reverse') $$,
  'P0001', 'the account balance is not enough',
  'reversing a manual inflow is blocked after its funds have been spent');

select is(
  (select count(*)::integer from public.financial_transactions
    where reverses_id=(select id from public.financial_transactions
      where idempotency_key='cpv-manual-in-1')),
  0, 'failed manual reversal creates no cash movement');

select is(
  (select round(current_balance,2)::text from public.v_account_balances
    where account_id='99000000-0000-0000-0000-000000000099'),
  '10.00', 'failed manual reversal leaves the cash balance unchanged');

select lives_ok(
  $$ select public.rpc_post_manual_transaction(
    '99000000-0000-0000-0000-000000000099',
    'in', 100, current_date, 'إيداع لتغطية العكس', 'cpv-manual-in-2') $$,
  'additional funds can restore the account balance');

select lives_ok(
  $$ select public.rpc_void_payment(
    (select id from public.customer_payments where reference_no='CPV-RECEIPT-1'),
    'إلغاء إيصال بعد استعادة الرصيد', 'cpv-void-success') $$,
  'receipt void succeeds when the account has enough cash');

select is(
  (select status from public.customer_payments where reference_no='CPV-RECEIPT-1'),
  'void', 'successful receipt void marks the customer payment void');

select is(
  (select count(*)::integer from public.financial_transactions
    where reverses_id=(select id from public.financial_transactions
      where source_type='customer_payment'
        and source_id=(select id from public.customer_payments where reference_no='CPV-RECEIPT-1')
        and reverses_id is null)),
  1, 'successful receipt void inserts exactly one linked reversal');

select is(
  (select round(current_balance,2)::text from public.v_account_balances
    where account_id='99000000-0000-0000-0000-000000000099'),
  '10.00', 'successful receipt void reduces cash by the original receipt amount');

select lives_ok(
  $$ select public.rpc_void_payment(
    (select id from public.customer_payments where reference_no='CPV-RECEIPT-1'),
    'إلغاء إيصال بعد استعادة الرصيد', 'cpv-void-success') $$,
  'retrying the same receipt void key returns the prior result');

select is(
  (select count(*)::integer from public.financial_transactions
    where reverses_id=(select id from public.financial_transactions
      where source_type='customer_payment'
        and source_id=(select id from public.customer_payments where reference_no='CPV-RECEIPT-1')
        and reverses_id is null)),
  1, 'an idempotent retry never duplicates the cash reversal');

insert into public.customer_payments
  (id, code, customer_id, account_id, amount, payment_date, method_code, created_by)
values
  ('99000000-0000-0000-0000-000000000097', 'CPV-MISSING-CASH',
   '99000000-0000-0000-0000-000000000098',
   '99000000-0000-0000-0000-000000000099',
   25, current_date, 'cash', '11111111-1111-1111-1111-111111111111');

select throws_ok(
  $$ select public.rpc_void_payment(
    '99000000-0000-0000-0000-000000000097',
    'إلغاء إيصال بلا حركة نقدية', 'cpv-void-missing-cash') $$,
  'P0001', 'the original cash movement for this customer payment is missing or duplicated',
  'a payment without exactly one source cash movement cannot be voided');

select is(
  (select status from public.customer_payments where id='99000000-0000-0000-0000-000000000097'),
  'active', 'missing source cash movement leaves the customer payment active');

select n, label, detail from tap.results where not ok;
select * from finish();
rollback;
