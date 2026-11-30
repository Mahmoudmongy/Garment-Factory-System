-- Supplier payments may be linked to one purchase invoice, but never
-- exceed that invoice's remaining unpaid amount.
begin;
select plan(12);
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

update public.financial_accounts set opening_balance = 1000000
 where id = (select id from public.financial_accounts order by code limit 1);

insert into public.suppliers(id,code,name)
values
 ('e6100000-0000-0000-0000-000000000001','SUP-LINK-1','Supplier invoice test'),
 ('e6100000-0000-0000-0000-000000000002','SUP-LINK-2','Other invoice supplier')
on conflict (id) do nothing;

insert into public.purchases
 (id,code,purchase_date,supplier,account_id,items_total,shipping,status,created_by,supplier_id,paid_now)
values
 ('e6110000-0000-0000-0000-000000000001','PUR-LINK-1',current_date,'Supplier invoice test',
  (select id from public.financial_accounts order by code limit 1),100,10,'active',
  '11111111-1111-1111-1111-111111111111','e6100000-0000-0000-0000-000000000001',30),
 ('e6110000-0000-0000-0000-000000000002','PUR-LINK-2',current_date,'Other invoice supplier',
  (select id from public.financial_accounts order by code limit 1),100,0,'active',
  '11111111-1111-1111-1111-111111111111','e6100000-0000-0000-0000-000000000002',0)
on conflict (id) do nothing;

set local role authenticated;

select lives_ok(
 $$ select public.rpc_pay_supplier(
   jsonb_build_object(
     'supplier','e6100000-0000-0000-0000-000000000001',
     'account',(select id from public.financial_accounts order by code limit 1),
     'amount',40,'date',current_date,'method','cash',
     'purchase_id','e6110000-0000-0000-0000-000000000001',
     'notes','دفعة على فاتورة المورد'
   ), 'supplier-invoice-link-1') $$,
 'partial supplier payment linked to its purchase invoice succeeds');

select is(
 (select purchase_id::text from public.supplier_payments
   where idempotency_key='supplier-invoice-link-1'),
 'e6110000-0000-0000-0000-000000000001',
 'supplier payment stores the selected purchase invoice');

select is(
 (select (items_total + shipping - paid_now - coalesce((select sum(sp.amount) from public.supplier_payments sp where sp.purchase_id = p.id and sp.status = 'active'),0))::numeric(14,2)::text from public.purchases p where p.id='e6110000-0000-0000-0000-000000000001'),
 '40.00','invoice outstanding reflects the linked partial payment');

select is(
 (select count(*)::text from public.financial_transactions t
   join public.supplier_payments p on p.id=t.source_id
  where t.source_type='supplier_payment'
    and p.idempotency_key='supplier-invoice-link-1'
    and t.direction='out' and t.amount=40),
 '1','linked payment has exactly one matching cash movement');

select lives_ok(
 $$ select public.rpc_pay_supplier(
   jsonb_build_object(
     'supplier','e6100000-0000-0000-0000-000000000001',
     'account',(select id from public.financial_accounts order by code limit 1),
     'amount',40,'date',current_date,'method','cash',
     'purchase_id','e6110000-0000-0000-0000-000000000001'
   ), 'supplier-invoice-link-1') $$,
 'same idempotency key safely replays the linked payment');

select is(
 (select count(*)::text from public.supplier_payments
   where idempotency_key='supplier-invoice-link-1'),
 '1','replay does not create a duplicate supplier payment');

select throws_ok(
 $$ select public.rpc_pay_supplier(
   jsonb_build_object(
     'supplier','e6100000-0000-0000-0000-000000000001',
     'account',(select id from public.financial_accounts order by code limit 1),
     'amount',41,'date',current_date,'method','cash',
     'purchase_id','e6110000-0000-0000-0000-000000000001'
   ), 'supplier-invoice-overpay') $$,
 'P0001',null,'payment exceeding the remaining invoice balance is rejected');

select is(
 (select count(*)::text from public.supplier_payments
   where idempotency_key='supplier-invoice-overpay'),
 '0','rejected overpayment leaves no payment document');

select throws_ok(
 $$ select public.rpc_pay_supplier(
   jsonb_build_object(
     'supplier','e6100000-0000-0000-0000-000000000001',
     'account',(select id from public.financial_accounts order by code limit 1),
     'amount',10,'date',current_date,'method','cash',
     'purchase_id','e6110000-0000-0000-0000-000000000002'
   ), 'supplier-invoice-wrong-owner') $$,
 'P0001',null,'invoice belonging to another supplier is rejected');

select lives_ok(
 $ select public.rpc_void_supplier_payment(
   (select id from public.supplier_payments where idempotency_key='supplier-invoice-link-1'),
   'test void linked supplier payment', 'supplier-invoice-link-void') $,
 'voiding a linked supplier payment succeeds');

select is(
 (select (items_total + shipping - paid_now - coalesce((select sum(sp.amount) from public.supplier_payments sp where sp.purchase_id = p.id and sp.status = 'active'),0))::numeric(14,2)::text from public.purchases p where p.id='e6110000-0000-0000-0000-000000000001'),
 '80.00','voiding the payment reopens the invoice balance');

select is(
 (select status from public.supplier_payments where idempotency_key='supplier-invoice-link-1'),
 'void','linked supplier payment retains its invoice reference after void');

rollback;
