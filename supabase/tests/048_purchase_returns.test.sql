-- 0116 — مرتجع مشتريات جزئي: الكمية، حساب المورد، والاسترداد النقدي.
begin;
select plan(19);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.suppliers (id, code, name)
values ('b0480000-0000-0000-0000-0000000000c1', 'T48_SUP', 'مورد 48'),
       ('b0480000-0000-0000-0000-0000000000c2', 'T48_SUP2', 'مورد 48-2');

insert into public.items (id, code, name, category, base_unit, default_cost)
values ('b0480000-0000-0000-0000-000000000101', 'T48_I1', 'صنف 48-1', 'thread', 'قطعة', 10);

create temp table t48_purchase as
select public.rpc_purchase_supplies(
  (select id from public.financial_accounts where code = 'CASH1'),
  current_date,
  '[{"item_id":"b0480000-0000-0000-0000-000000000101","quantity":10,"unit_cost":10}]'::jsonb,
  0, null, null, null, null, '{}'::jsonb, 't48-buy',
  'b0480000-0000-0000-0000-0000000000c1', 0) as p;

select is(
  (select remaining_quantity from public.rpc_purchase_returnable(
     (select (p ->> 'id')::uuid from t48_purchase))),
  10.000::numeric,
  'A: كل الكمية قابلة للإرجاع قبل أي مرتجع');

select lives_ok(
  format($q$ select public.rpc_create_purchase_return(
    %L, current_date,
    jsonb_build_array(jsonb_build_object(
      'purchase_line_id', (select id from public.purchase_lines
                            where purchase_id = %L),
      'quantity', 3)),
    'مرتجع 48', null, 0, 't48-ret') $q$,
    (select (p ->> 'id')::uuid from t48_purchase),
    (select (p ->> 'id')::uuid from t48_purchase)),
  'A: إنشاء مرتجع جزئي ينجح');

select is(
  public.fn_on_hand('b0480000-0000-0000-0000-000000000101', 'factory', null),
  7.000::numeric,
  'A: المخزون ينقص بالكمية المرتجعة');

select is(
  (select outstanding_balance from public.v_supplier_balances
    where supplier_id = 'b0480000-0000-0000-0000-0000000000c1'),
  70.00::numeric,
  'A: مستحق المورد ينقص بقيمة المرتجع');

select is(
  (select total from public.purchase_returns where idempotency_key = 't48-ret'),
  30.00::numeric,
  'A: قيمة المرتجع = الكمية × تكلفة بند الشراء');

select is(
  (select remaining_quantity from public.rpc_purchase_returnable(
     (select (p ->> 'id')::uuid from t48_purchase))),
  7.000::numeric,
  'A: المتاح للإرجاع ينقص بعد المستند');

select throws_ok(
  format($q$ select public.rpc_create_purchase_return(
    %L, current_date,
    jsonb_build_array(jsonb_build_object(
      'purchase_line_id', (select id from public.purchase_lines
                            where purchase_id = %L),
      'quantity', 8)),
    'زيادة', null, 0, 't48-ret-over') $q$,
    (select (p ->> 'id')::uuid from t48_purchase),
    (select (p ->> 'id')::uuid from t48_purchase)),
  'P0001', 'return quantity exceeds the remaining quantity of صنف 48-1',
  'A: تجاوز الكمية المتبقية يُرفض');

select throws_ok(
  format($q$ select public.rpc_void_purchase(%L, 'إلغاء', 't48-void-purchase') $q$,
    (select (p ->> 'id')::uuid from t48_purchase)),
  'P0001', 'this purchase has active returns; void them first',
  'A: لا يمكن إلغاء فاتورة عليها مرتجع ساري');

select lives_ok(
  $$ select public.rpc_void_purchase_return(
       (select id from public.purchase_returns where idempotency_key = 't48-ret'),
       'إلغاء المرتجع', 't48-void-ret') $$,
  'A: إلغاء المرتجع ينجح');

select is(
  public.fn_on_hand('b0480000-0000-0000-0000-000000000101', 'factory', null),
  10.000::numeric,
  'A: الإلغاء يرجع الكمية للمخزن');

select is(
  (select outstanding_balance from public.v_supplier_balances
    where supplier_id = 'b0480000-0000-0000-0000-0000000000c1'),
  100.00::numeric,
  'A: الإلغاء يرجع مستحق المورد');

select is(
  (select status from public.purchase_returns where idempotency_key = 't48-ret'),
  'void',
  'A: المستند يصبح ملغيًا');

select throws_ok(
  $$ select public.rpc_void_purchase_return(
       (select id from public.purchase_returns where idempotency_key = 't48-ret'),
       'إلغاء تاني', 't48-void-ret-2') $$,
  'P0001', 'this purchase return is already void',
  'A: لا يُلغى المرتجع مرتين');

-- ---------------------------------------------------------------- B: refund
create temp table t48_paid as
select public.rpc_purchase_supplies(
  (select id from public.financial_accounts where code = 'CASH1'),
  current_date,
  '[{"item_id":"b0480000-0000-0000-0000-000000000101","quantity":10,"unit_cost":10}]'::jsonb,
  0, null, null, null, null, '{}'::jsonb, 't48-buy-paid',
  'b0480000-0000-0000-0000-0000000000c2', 100) as p;

select public.rpc_create_purchase_return(
  (select (p ->> 'id')::uuid from t48_paid), current_date,
  jsonb_build_array(jsonb_build_object(
    'purchase_line_id', (select id from public.purchase_lines
                          where purchase_id = (select (p ->> 'id')::uuid from t48_paid)),
    'quantity', 2)),
  'مرتجع مع استرداد',
  (select id from public.financial_accounts where code = 'CASH1'),
  20, 't48-refund');

select is(
  (select refunded_amount from public.purchase_returns where idempotency_key = 't48-refund'),
  20.00::numeric,
  'B: مبلغ الاسترداد محفوظ في المستند');

select is(
  (select to_char(returns_total, 'FM999999990.00') || '/'
          || to_char(refunded_total, 'FM999999990.00') || '/'
          || to_char(outstanding_balance, 'FM999999990.00')
     from public.v_supplier_balances
    where supplier_id = 'b0480000-0000-0000-0000-0000000000c2'),
  '20.00/20.00/0.00',
  'B: المرتجع والاسترداد يتقاصّان على حساب المورد');

select is(
  (select count(*) from public.financial_transactions
    where source_type = 'purchase_return'
      and source_id = (select id from public.purchase_returns where idempotency_key = 't48-refund')),
  1::bigint,
  'B: حركة قبض واحدة للاسترداد');

select lives_ok(
  $$ select public.rpc_void_purchase_return(
       (select id from public.purchase_returns where idempotency_key = 't48-refund'),
       'إلغاء الاسترداد', 't48-void-refund') $$,
  'B: إلغاء مرتجع الاسترداد ينجح');

select is(
  (select count(*) from public.financial_transactions
    where source_type = 'reversal'
      and reverses_id = (select id from public.financial_transactions
                          where source_type = 'purchase_return'
                            and source_id = (select id from public.purchase_returns
                                             where idempotency_key = 't48-refund'))),
  1::bigint,
  'B: الاسترداد يُعكس بحركة صرف واحدة');

select is(
  (select to_char(returns_total, 'FM999999990.00') || '/'
          || to_char(refunded_total, 'FM999999990.00') || '/'
          || to_char(outstanding_balance, 'FM999999990.00')
     from public.v_supplier_balances
    where supplier_id = 'b0480000-0000-0000-0000-0000000000c2'),
  '0.00/0.00/0.00',
  'B: إلغاء المرتجع يمسح أثره من حساب المورد');

select * from finish();
rollback;
