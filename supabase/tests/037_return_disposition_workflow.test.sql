-- Return disposition workflow: rework, stock, and automatic scrap credit.
begin;
select plan(22);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.customers (id, code, name, op_letter)
values ('44000000-0000-0000-0000-000000000102', 'RETWF_CUS', 'عميل دورة المرتجعات', 'W')
on conflict (id) do nothing;

insert into public.employees
  (id, code, full_name, job_title, department, employment_type, phone, status)
values
  ('54000000-0000-0000-0000-000000000102', 'RETWF_EMP', 'عامل دورة المرتجعات',
   'خياط', 'الإنتاج', 'worker', '01000000102', 'active')
on conflict (id) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, order_date, status, created_by)
values
  ('64000000-0000-0000-0000-000000000102', 'RETWF_ORDER',
   '44000000-0000-0000-0000-000000000102', 'موديل دورة المرتجعات', 125, 5,
   current_date, 'open', '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.production_order_stages
  (order_id, seq, stage_code, name_ar, rate, depends_on)
values
  ('64000000-0000-0000-0000-000000000102', 1, 'finish', 'التشطيب', 5, '{}')
on conflict (order_id, stage_code) do nothing;

insert into public.bundles
  (id, order_id, op_code, quantity, color, size, status, created_by)
values
  ('74000000-0000-0000-0000-000000000102',
   '64000000-0000-0000-0000-000000000102', 'RETWF_BND', 5, 'كحلي', 'M', 'done',
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.work_assignments
  (id, bundle_id, stage_code, employee_id, quantity, rate, status, created_by)
values
  ('84000000-0000-0000-0000-000000000102',
   '74000000-0000-0000-0000-000000000102', 'finish',
   '54000000-0000-0000-0000-000000000102', 5, 5, 'open',
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.work_receipts
  (id, assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
values
  ('94000000-0000-0000-0000-000000000102',
   '84000000-0000-0000-0000-000000000102', 5, 0, 0, 25,
   current_date, '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

update public.work_assignments
   set status = 'received'
 where id = '84000000-0000-0000-0000-000000000102';

insert into public.deliveries
  (id, order_id, code, quantity, delivery_date, unit_price, created_by)
values
  ('a4000000-0000-0000-0000-000000000102',
   '64000000-0000-0000-0000-000000000102', 'RETWF_DLV', 5, current_date, 125,
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.delivery_lines (id, delivery_id, color, size, quantity)
values
  ('a5000000-0000-0000-0000-000000000102',
   'a4000000-0000-0000-0000-000000000102', 'كحلي', 'M', 5)
on conflict (id) do nothing;

-- Scrap creates the return and its credit note in one transaction.
select lives_ok(
  $q$ select public.rpc_create_customer_return(
       'a4000000-0000-0000-0000-000000000102',
       '[{"delivery_line_id":"a5000000-0000-0000-0000-000000000102","quantity":1,"reason":"تالف لا يصلح","disposition":"scrap"}]'::jsonb,
       current_date, null, 'retwf-scrap-1') $q$,
  'scrap return automatically creates its credit note');

select is(
  (select count(*)::integer from public.credit_notes
    where customer_id='44000000-0000-0000-0000-000000000102' and status='active'),
  1, 'scrap creates exactly one active credit note');

select is(
  (select amount::text from public.credit_notes
    where customer_id='44000000-0000-0000-0000-000000000102' and status='active'),
  '125.00', 'automatic scrap credit uses the frozen delivery price');

select is(
  (select credit_notes_total::text from public.v_customer_balances
    where customer_id='44000000-0000-0000-0000-000000000102'),
  '125.00', 'automatic scrap credit reduces customer receivable immediately');

select is(
  (select credited_quantity from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-scrap-1')
        and disposition='scrap' limit 1)),
  1, 'the scrap line is fully credited automatically');

select is(
  (select jsonb_array_length(active_credit_notes) from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-scrap-1')
        and disposition='scrap' limit 1)),
  1, 'finance users can see the active credit note needed for reversal');

-- Reverse the financial note first; only then can the operational return reverse.
select throws_ok(
  $q$ select public.rpc_create_delivery_lines(
       '64000000-0000-0000-0000-000000000102',
       '[{"colour":"كحلي","size":"M","quantity":2}]'::jsonb,
       current_date, 'محاولة تسليم قطعة معتمدة دائنًا', 'retwf-redelivery-blocked') $q$,
  'P0001', 'a credited stock piece cannot be redelivered while its credit note is active');

select throws_ok(
  $q$ select public.rpc_void_customer_return(
       (select id from public.customer_returns where idempotency_key='retwf-scrap-1'),
       'محاولة عكس المرتجع قبل الإشعار', 'retwf-scrap-return-void-blocked') $q$,
  'P0001', 'return cannot be voided while its credit note remains active');

select lives_ok(
  $q$ select public.rpc_void_credit_note(
       (select id from public.credit_notes
         where customer_id='44000000-0000-0000-0000-000000000102' and status='active'),
       'عكس إشعار الإعدام للاختبار', 'retwf-scrap-cn-void') $q$,
  'automatic scrap credit can be reversed with the credit-note RPC');

select lives_ok(
  $q$ select public.rpc_void_customer_return(
       (select id from public.customer_returns where idempotency_key='retwf-scrap-1'),
       'عكس مرتجع الإعدام للاختبار', 'retwf-scrap-return-void') $q$,
  'scrap return can be reversed after its credit note is voided');

select is(
  (select credit_notes_total::text from public.v_customer_balances
    where customer_id='44000000-0000-0000-0000-000000000102'),
  '0.00', 'voiding the credit note restores the customer balance');

-- Rework is financially neutral and becomes redeliverable only after approval.
select lives_ok(
  $q$ select public.rpc_create_customer_return(
       'a4000000-0000-0000-0000-000000000102',
       '[{"delivery_line_id":"a5000000-0000-0000-0000-000000000102","quantity":2,"reason":"إصلاح خياطة","disposition":"rework"}]'::jsonb,
       current_date, null, 'retwf-rework-1') $q$,
  'rework return is recorded without a credit note');

select is(
  (select rework_status from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1'))),
  'pending', 'rework starts in pending status');

select is(
  (select creditable_quantity from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1'))),
  0, 'pending rework has no creditable quantity');

select lives_ok(
  $q$ select public.rpc_complete_customer_return_rework(
       (select id from public.customer_return_lines
         where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1')),
       'تمت إعادة المعالجة والفحص', 'retwf-rework-done-1') $q$,
  'authorized user can approve completed rework');

select is(
  (select disposition || ':' || rework_status from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1'))),
  'stock:completed', 'completed rework becomes stock available for redelivery');

select lives_ok(
  $q$ select public.rpc_create_return_credit_note(
       (select id from public.customer_returns where idempotency_key='retwf-rework-1'),
       jsonb_build_array(jsonb_build_object(
         'return_line_id', (select id from public.customer_return_lines
           where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1')),
         'quantity', 1)),
       'اعتماد قطعة من مرتجع المخزن', current_date, 'retwf-stock-credit-1') $q$,
  'stock return can receive a separate manual credit approval');

select is(
  (select credited_quantity from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1'))),
  1, 'only the manually credited stock quantity is financially approved');

select is(
  (select creditable_quantity from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1'))),
  1, 'the remaining stock quantity can still be approved separately');

select lives_ok(
  $q$ select public.rpc_void_credit_note(
       (select id from public.credit_notes
         where customer_id='44000000-0000-0000-0000-000000000102' and status='active'),
       'عكس اعتماد قطعة المخزن للاختبار', 'retwf-stock-credit-void') $q$,
  'stock credit approval can be reversed');

select is(
  (select creditable_quantity from public.v_ui_customer_returns
    where return_line_id=(select id from public.customer_return_lines
      where return_id=(select id from public.customer_returns where idempotency_key='retwf-rework-1'))),
  2, 'voiding the stock credit restores the full uncredited quantity');

select lives_ok(
  $q$ select public.rpc_create_delivery_lines(
       '64000000-0000-0000-0000-000000000102',
       '[{"colour":"كحلي","size":"M","quantity":2}]'::jsonb,
       current_date, 'إعادة تسليم بعد إعادة المعالجة', 'retwf-redelivery-1') $q$,
  'uncredited completed rework creates capacity for a later delivery');

select n, label, detail from tap.results where not ok;
select * from finish();
rollback;
