-- Worker payment void must reverse cash and restore the worker subledger.
begin;
select plan(13);
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.employees(id,code,full_name,status)
values ('e3000000-0000-0000-0000-000000000001','WVOID001','عامل اختبار إلغاء الدفعة','active')
on conflict (id) do nothing;

insert into public.employee_pay_terms
  (employee_id,pay_basis,daily_wage,effective_from,created_by)
values
  ('e3000000-0000-0000-0000-000000000001','daily',100,current_date,'11111111-1111-1111-1111-111111111111')
on conflict (employee_id,effective_from,stage_key) do update
  set pay_basis='daily',daily_wage=100,monthly_salary=0;

insert into public.employee_attendance (employee_id, work_date, days, created_by)
values ('e3000000-0000-0000-0000-000000000001', current_date, 1,
        '11111111-1111-1111-1111-111111111111')
on conflict (employee_id, work_date) do update set days = 1;

select is(
  (select round(public.fn_worker_due('e3000000-0000-0000-0000-000000000001'),2)::text),
  '100.00',
  'the fixed-wage worker has an accrued due before payment');

insert into public.worker_payments
  (id,code,employee_id,account_id,amount,period_from,period_to,payment_date,notes,created_by)
values
  ('e4000000-0000-0000-0000-000000000001','WVOIDPAY1',
   'e3000000-0000-0000-0000-000000000001',
   (select id from public.financial_accounts order by code limit 1),
   100,current_date,current_date,current_date,'دفعة اختبار', '11111111-1111-1111-1111-111111111111');

insert into public.financial_transactions
  (account_id,transaction_date,direction,amount,description,source_type,source_id,created_by)
select p.account_id,p.payment_date,'out',p.amount,'دفعة اختبار','worker_payment',p.id,
       '11111111-1111-1111-1111-111111111111'
  from public.worker_payments p where p.id='e4000000-0000-0000-0000-000000000001';

select is(
  (select round(public.fn_worker_due('e3000000-0000-0000-0000-000000000001'),2)::text),
  '0.00',
  'an active payout reduces the fixed-wage worker due');

select lives_ok(
  $$ select public.rpc_void_worker_payment(
    'e4000000-0000-0000-0000-000000000001',
    'تصحيح دفعة تجريبية',
    'worker-payment-void-regression') $$,
  'the dedicated worker-payment void succeeds');

select is(
  (select status from public.worker_payments where id='e4000000-0000-0000-0000-000000000001'),
  'void',
  'the payment is retained with void status');

select is(
  (select round(public.fn_worker_due('e3000000-0000-0000-0000-000000000001'),2)::text),
  '100.00',
  'voiding the payment restores the worker due');

select is(
  (select round(earnings_total,2)::text from public.v_ui_workers
    where id='e3000000-0000-0000-0000-000000000001'),
  '100.00',
  'the worker screen shows the fixed-wage accrual');

select is(
  (select round(paid_total,2)::text from public.v_ui_workers
    where id='e3000000-0000-0000-0000-000000000001'),
  '0.00',
  'the worker screen excludes void payouts from paid total');

select is(
  (select round(due_total,2)::text from public.v_worker_due
    where employee_id='e3000000-0000-0000-0000-000000000001'),
  '100.00',
  'the worker due view excludes void payouts');

select is(
  (select round(already_paid,2)::text from public.fn_period_due(
    'e3000000-0000-0000-0000-000000000001',current_date,current_date)),
  '0.00',
  'period payroll excludes void payouts');

select is(
  (select count(*)::text from public.financial_transactions
    where reverses_id=(select id from public.financial_transactions
      where source_type='worker_payment' and source_id='e4000000-0000-0000-0000-000000000001')),
  '1',
  'voiding a worker payment creates exactly one cash reversal');

select is(
  (select (sum(case when direction='in' then amount else -amount end))::text
    from public.financial_transactions
   where id in (select id from public.financial_transactions
      where source_type='worker_payment' and source_id='e4000000-0000-0000-0000-000000000001')
      or reverses_id in (select id from public.financial_transactions
      where source_type='worker_payment' and source_id='e4000000-0000-0000-0000-000000000001')),
  '0.00',
  'the original payout and its reversal net to zero cash movement');

select throws_ok(
  $$ select public.rpc_reverse_financial_transaction(
    (select id from public.financial_transactions
      where source_type='worker_payment'
        and source_id='e4000000-0000-0000-0000-000000000001'),
    'محاولة عكس عام','worker-payment-generic-reverse') $$,
  'P0001', null,
  'generic reversal cannot bypass the source document void');

select is(
  (select count(*)::text from jsonb_array_elements(
      public.rpc_report('payroll',current_date,current_date)) x
   where x->>'code'='WVOIDPAY1'),
  '0',
  'payroll report excludes void worker payments');

select * from finish();
rollback;
