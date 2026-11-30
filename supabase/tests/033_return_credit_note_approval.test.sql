-- Explicit customer-return credit-note approval.
-- Registering a return alone must not affect the customer's receivable.
begin;
select plan(14);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.customers (id, code, name, op_letter)
values ('43000000-0000-0000-0000-000000000098', 'RETCR_CUS', 'عميل اعتماد مرتجع', 'Q')
on conflict (id) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, unit_price, quantity, order_date, status, created_by)
values
  ('63000000-0000-0000-0000-000000000098', 'RETCR_ORDER',
   '43000000-0000-0000-0000-000000000098', 'موديل اعتماد مرتجع', 125, 5,
   current_date, 'open', '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.deliveries
  (id, order_id, code, quantity, delivery_date, unit_price, created_by)
values
  ('73000000-0000-0000-0000-000000000098',
   '63000000-0000-0000-0000-000000000098', 'RETCR_DLV', 5, current_date, 125,
   '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.delivery_lines
  (id, delivery_id, color, size, quantity)
values
  ('83000000-0000-0000-0000-000000000098', '73000000-0000-0000-0000-000000000098', 'كحلي', 'M', 3),
  ('83000000-0000-0000-0000-000000000099', '73000000-0000-0000-0000-000000000098', 'كحلي', 'L', 2)
on conflict (id) do nothing;

insert into public.customer_returns
  (id, code, order_id, delivery_id, returned_on, created_by)
values
  ('93000000-0000-0000-0000-000000000098', 'RETCR_RET',
   '63000000-0000-0000-0000-000000000098', '73000000-0000-0000-0000-000000000098',
   current_date, '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

insert into public.customer_return_lines
  (id, return_id, delivery_line_id, color, size, quantity, reason, disposition)
values
  ('a3000000-0000-0000-0000-000000000098', '93000000-0000-0000-0000-000000000098',
   '83000000-0000-0000-0000-000000000098', 'كحلي', 'M', 3, 'مقاس غير مناسب', 'scrap'),
  ('a3000000-0000-0000-0000-000000000099', '93000000-0000-0000-0000-000000000098',
   '83000000-0000-0000-0000-000000000099', 'كحلي', 'L', 2, 'إصلاح خياطة', 'rework')
on conflict (id) do nothing;

select is(
  (select count(*)::integer from public.credit_notes
    where customer_id = '43000000-0000-0000-0000-000000000098'),
  0, 'recording a return alone creates no credit note');

select is(
  (select creditable_quantity from public.v_ui_customer_returns
    where return_line_id = 'a3000000-0000-0000-0000-000000000099'),
  0, 'rework return lines are never eligible for a credit note');

select is(
  (select creditable_quantity from public.v_ui_customer_returns
    where return_line_id = 'a3000000-0000-0000-0000-000000000098'),
  3, 'non-rework returned pieces await explicit financial approval');

select throws_ok(
  $$ select public.rpc_create_return_credit_note(
       '93000000-0000-0000-0000-000000000098',
       '[{"return_line_id":"a3000000-0000-0000-0000-000000000099","quantity":1}]'::jsonb,
       'اعتماد مرتجع إصلاح', current_date, 'retcr-rework') $$,
  'P0001', null, 'a return designated for repair cannot be credited');

select lives_ok(
  $$ select public.rpc_create_return_credit_note(
       '93000000-0000-0000-0000-000000000098',
       '[{"return_line_id":"a3000000-0000-0000-0000-000000000098","quantity":2}]'::jsonb,
       'اعتماد القطع كإشعار دائن', current_date, 'retcr-credit-1') $$,
  'an authorized user can approve returned pieces as a credit note');

select is(
  (select amount::text from public.credit_notes
    where customer_id = '43000000-0000-0000-0000-000000000098'
      and status = 'active'),
  '250.00', 'credit amount is quantity multiplied by the original delivery price');

select is(
  (select credit_notes_total::text from public.v_customer_balances
    where customer_id = '43000000-0000-0000-0000-000000000098'),
  '250.00', 'only the approved credit note reduces the customer balance');

select is(
  (select credited_quantity from public.v_ui_customer_returns
    where return_line_id = 'a3000000-0000-0000-0000-000000000098'),
  2, 'the return line records the approved credited quantity');

select is(
  (select creditable_quantity from public.v_ui_customer_returns
    where return_line_id = 'a3000000-0000-0000-0000-000000000098'),
  1, 'only the uncredited remainder remains available');

select lives_ok(
  $$ select public.rpc_create_return_credit_note(
       '93000000-0000-0000-0000-000000000098',
       '[{"return_line_id":"a3000000-0000-0000-0000-000000000098","quantity":2}]'::jsonb,
       'اعتماد القطع كإشعار دائن', current_date, 'retcr-credit-1') $$,
  'retrying the same approval key is idempotent');

select is(
  (select count(*)::integer from public.credit_notes
    where customer_id = '43000000-0000-0000-0000-000000000098'),
  1, 'an idempotent retry never creates a second credit note');

select throws_ok(
  $$ select public.rpc_create_return_credit_note(
       '93000000-0000-0000-0000-000000000098',
       '[{"return_line_id":"a3000000-0000-0000-0000-000000000098","quantity":2}]'::jsonb,
       'اعتماد كمية إضافية', current_date, 'retcr-credit-over') $$,
  'P0001', null, 'the same returned quantity cannot be credited twice');

select throws_ok(
  $$ select public.rpc_void_customer_return(
       '93000000-0000-0000-0000-000000000098', 'محاولة عكس قبل إلغاء الإشعار',
       'retcr-void-blocked') $$,
  'P0001', 'void the active credit note before voiding this return',
  'a return with an active credit note cannot be voided');

select lives_ok(
  $$ select public.rpc_void_credit_note(
       (select id from public.credit_notes
         where customer_id = '43000000-0000-0000-0000-000000000098' and status = 'active'),
       'إلغاء إشعار الاختبار', 'retcr-credit-void') $$,
  'the approved credit note can be voided through its dedicated RPC');

select is(
  (select creditable_quantity from public.v_ui_customer_returns
    where return_line_id = 'a3000000-0000-0000-0000-000000000098'),
  3, 'voiding the credit note restores the eligible quantity');

select lives_ok(
  $$ select public.rpc_void_customer_return(
       '93000000-0000-0000-0000-000000000098', 'عكس المرتجع بعد إلغاء الإشعار',
       'retcr-void-after-credit') $$,
  'the return can be voided after its credit note is voided');

select * from finish();
rollback;
