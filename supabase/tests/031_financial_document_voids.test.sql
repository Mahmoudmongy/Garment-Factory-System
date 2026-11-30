-- Atomic and idempotent voiding across supplier payments, expenses,
-- transfers and purchases. Purchase void must not create negative stock.
begin;
select plan(39);
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

create temp table test_void_ids(transfer_group uuid);

insert into public.suppliers(id,code,name)
values ('e5000000-0000-0000-0000-000000000001','SUP-VOID-1','Void test supplier')
on conflict (id) do nothing;

-- Supplier payment: source ledger and cash must be voided atomically.
insert into public.supplier_payments
  (id,code,supplier_id,account_id,payment_date,amount,notes,created_by)
values
  ('e5100000-0000-0000-0000-000000000001','SPY-VOID-1',
   'e5000000-0000-0000-0000-000000000001',
   (select id from public.financial_accounts order by code limit 1),
   current_date,50,'supplier void test','11111111-1111-1111-1111-111111111111');

insert into public.financial_transactions
  (id,account_id,transaction_date,direction,amount,description,source_type,source_id,created_by)
values
  ('e5110000-0000-0000-0000-000000000001',
   (select id from public.financial_accounts order by code limit 1),
   current_date,'out',50,'supplier void test','supplier_payment',
   'e5100000-0000-0000-0000-000000000001','11111111-1111-1111-1111-111111111111');

select lives_ok(
  $$ select public.rpc_void_supplier_payment(
    'e5100000-0000-0000-0000-000000000001',
    'تصحيح سداد المورد','supplier-void-regression') $$$,
  'supplier payment void succeeds');

select is(
  (select status from public.supplier_payments where id='e5100000-0000-0000-0000-000000000001'),
  'void','supplier payment is marked void');

select is(
  (select count(*)::text from public.financial_transactions where reverses_id='e5110000-0000-0000-0000-000000000001'),
  '1','supplier payment creates one cash reversal');

select is(
  (select direction from public.financial_transactions where reverses_id='e5110000-0000-0000-0000-000000000001'),
  'in','supplier payment reversal returns money to the paying account');

select lives_ok(
  $$ select public.rpc_void_supplier_payment(
    'e5100000-0000-0000-0000-000000000001',
    'تصحيح سداد المورد','supplier-void-regression') $$$,
  'same supplier void key replays safely');

select is(
  (select count(*)::text from public.financial_transactions where reverses_id='e5110000-0000-0000-0000-000000000001'),
  '1','supplier void replay does not duplicate cash reversal');

select throws_ok(
  $$ select public.rpc_void_supplier_payment(
    'e5100000-0000-0000-0000-000000000001',
    'محاولة ثانية','supplier-void-regression-2') $$$,
  'P0001',null,'a second supplier void with a different key is rejected');

-- A supplier payment with no original cash movement must remain active.
insert into public.supplier_payments
  (id,code,supplier_id,account_id,payment_date,amount,notes,created_by)
values
  ('e5100000-0000-0000-0000-000000000002','SPY-VOID-2',
   'e5000000-0000-0000-0000-000000000001',
   (select id from public.financial_accounts order by code limit 1),
   current_date,25,'missing cash movement','11111111-1111-1111-1111-111111111111');

select throws_ok(
  $ select public.rpc_void_supplier_payment(
    'e5100000-0000-0000-0000-000000000002',
    'محاولة عكس بدون حركة نقدية','supplier-void-missing-cash') $$,
  'P0001',null,'supplier payment without its cash movement cannot be voided');

select is(
  (select status from public.supplier_payments where id='e5100000-0000-0000-0000-000000000002'),
  'active','failed supplier void leaves the payment active');

-- Expense: the expense status and cash movement must move together.
insert into public.expenses
  (id,code,category_id,account_id,amount,expense_date,description,created_by)
values
  ('e5200000-0000-0000-0000-000000000001','EXP-VOID-1',
   (select id from public.expense_categories order by name_ar limit 1),
   (select id from public.financial_accounts order by code limit 1),
   25,current_date,'expense void test','11111111-1111-1111-1111-111111111111');

insert into public.financial_transactions
  (id,account_id,transaction_date,direction,amount,description,source_type,source_id,created_by)
values
  ('e5210000-0000-0000-0000-000000000001',
   (select id from public.financial_accounts order by code limit 1),
   current_date,'out',25,'expense void test','expense',
   'e5200000-0000-0000-0000-000000000001','11111111-1111-1111-1111-111111111111');

select lives_ok(
  $$ select public.rpc_void_expense(
    'e5200000-0000-0000-0000-000000000001',
    'تصحيح المصروف','expense-void-regression') $$$,
  'expense void succeeds');

select is(
  (select status from public.expenses where id='e5200000-0000-0000-0000-000000000001'),
  'void','expense is marked void');

select is(
  (select count(*)::text from public.financial_transactions where reverses_id='e5210000-0000-0000-0000-000000000001'),
  '1','expense creates one cash reversal');

select is(
  (select direction from public.financial_transactions where reverses_id='e5210000-0000-0000-0000-000000000001'),
  'in','expense reversal returns money to the paying account');

select lives_ok(
  $$ select public.rpc_void_expense(
    'e5200000-0000-0000-0000-000000000001',
    'تصحيح المصروف','expense-void-regression') $$$,
  'same expense void key replays safely');

select is(
  (select count(*)::text from public.financial_transactions where reverses_id='e5210000-0000-0000-0000-000000000001'),
  '1','expense replay does not duplicate cash reversal');

select throws_ok(
  $$ select public.rpc_void_expense(
    'e5200000-0000-0000-0000-000000000001',
    'محاولة ثانية','expense-void-regression-2') $$$,
  'P0001',null,'a second expense void with a different key is rejected');

insert into public.expenses
  (id,code,category_id,account_id,amount,expense_date,description,created_by)
values
  ('e5200000-0000-0000-0000-000000000002','EXP-VOID-2',
   (select id from public.expense_categories order by name_ar limit 1),
   (select id from public.financial_accounts order by code limit 1),
   12,current_date,'missing cash movement','11111111-1111-1111-1111-111111111111');

select throws_ok(
  $ select public.rpc_void_expense(
    'e5200000-0000-0000-0000-000000000002',
    'محاولة عكس بدون حركة نقدية','expense-void-missing-cash') $$,
  'P0001',null,'expense without its cash movement cannot be voided');

select is(
  (select status from public.expenses where id='e5200000-0000-0000-0000-000000000002'),
  'active','failed expense void leaves the expense active');

-- Transfer: exactly two linked legs are reversed once, and the destination
-- account is checked before money is removed from it.
update public.financial_accounts
   set opening_balance=1000
 where id=(select id from public.financial_accounts order by code limit 1);
update public.financial_accounts
   set opening_balance=0
 where id=(select id from public.financial_accounts order by code offset 1 limit 1);

insert into test_void_ids(transfer_group)
select (public.rpc_transfer_funds(
  (select id from public.financial_accounts order by code limit 1),
  (select id from public.financial_accounts order by code offset 1 limit 1),
  10,current_date,'transfer void test','transfer-void-regression'
)->>'transfer_group_id')::uuid;

select lives_ok(
  $$ select public.rpc_void_transfer(
    (select transfer_group from test_void_ids),
    'تصحيح التحويل','transfer-void-regression') $$$,
  'transfer void succeeds');

select is(
  (select count(*)::text from public.financial_transactions r
    where r.reverses_id in (select id from public.financial_transactions
      where transfer_group_id=(select transfer_group from test_void_ids) and source_type='transfer')),
  '2','both transfer legs are reversed exactly once');

select is(
  (select sum(case when direction='in' then amount else -amount end)::text
     from public.financial_transactions
    where id in (select id from public.financial_transactions
      where transfer_group_id=(select transfer_group from test_void_ids) and source_type='transfer')
       or reverses_id in (select id from public.financial_transactions
      where transfer_group_id=(select transfer_group from test_void_ids) and source_type='transfer')),
  '0.00','both transfer legs and their reversals net to zero');

select lives_ok(
  $$ select public.rpc_void_transfer(
    (select transfer_group from test_void_ids),
    'تصحيح التحويل','transfer-void-regression') $$$,
  'same transfer void key replays safely');

select is(
  (select count(*)::text from public.financial_transactions r
    where r.reverses_id in (select id from public.financial_transactions
      where transfer_group_id=(select transfer_group from test_void_ids) and source_type='transfer')),
  '2','transfer replay does not duplicate either reversal');

select throws_ok(
  $$ select public.rpc_void_transfer(
    (select transfer_group from test_void_ids),
    'محاولة ثانية','transfer-void-regression-2') $$$,
  'P0001',null,'a second transfer void with a different key is rejected');

-- A transfer cannot be reversed after its destination funds have been spent.
delete from test_void_ids;
insert into test_void_ids(transfer_group)
select (public.rpc_transfer_funds(
  (select id from public.financial_accounts order by code limit 1),
  (select id from public.financial_accounts order by code offset 1 limit 1),
  10,current_date,'transfer spent before void','transfer-void-spent') ->>'transfer_group_id')::uuid;

insert into public.financial_transactions
  (account_id,transaction_date,direction,amount,description,source_type,source_id,created_by)
values
  ((select id from public.financial_accounts order by code offset 1 limit 1),
   current_date,'out',10,'spend destination funds','manual',null,
   '11111111-1111-1111-1111-111111111111');

select throws_ok(
  $ select public.rpc_void_transfer(
    (select transfer_group from test_void_ids),
    'عكس بعد إنفاق الرصيد','transfer-void-insufficient-destination') $$,
  'P0001',null,'transfer reversal is blocked when destination funds were spent');

select is(
  (select count(*)::text from public.financial_transactions r
    where r.reverses_id in (select id from public.financial_transactions
      where transfer_group_id=(select transfer_group from test_void_ids order by transfer_group desc limit 1)
        and source_type='transfer')),
  '0','failed transfer void creates no partial reversal legs');

-- Purchase: reverse stock from the exact original warehouse and reverse any
-- paid-now cash. Do not void if the stock has already left that warehouse.
insert into public.items(id,code,name,category,base_unit,default_cost)
values
 ('e5300000-0000-0000-0000-000000000001','ITM-VOID-1','Purchase void item A','other','قطعة',10),
 ('e5300000-0000-0000-0000-000000000002','ITM-VOID-2','Purchase void item B','other','قطعة',10)
on conflict (id) do nothing;

insert into public.purchases
  (id,code,purchase_date,supplier,account_id,items_total,shipping,status,created_by,supplier_id,paid_now)
values
 ('e5310000-0000-0000-0000-000000000001','PUR-VOID-1',current_date,'Void test supplier',
  (select id from public.financial_accounts order by code limit 1),20,0,'active',
  '11111111-1111-1111-1111-111111111111',
  'e5000000-0000-0000-0000-000000000001',10),
 ('e5310000-0000-0000-0000-000000000002','PUR-VOID-2',current_date,'Void test supplier',
  (select id from public.financial_accounts order by code limit 1),20,0,'active',
  '11111111-1111-1111-1111-111111111111',
  'e5000000-0000-0000-0000-000000000001',10);

insert into public.purchase_lines(purchase_id,item_id,quantity,unit,unit_cost)
values
 ('e5310000-0000-0000-0000-000000000001','e5300000-0000-0000-0000-000000000001',2,'قطعة',10),
 ('e5310000-0000-0000-0000-000000000002','e5300000-0000-0000-0000-000000000002',2,'قطعة',10);

insert into public.inventory_transactions
  (id,transaction_date,txn_type,direction,item_id,warehouse_id,quantity,unit,unit_cost,ownership,source_type,source_id,created_by)
values
 ('e5320000-0000-0000-0000-000000000001',current_date,'receipt','in',
  'e5300000-0000-0000-0000-000000000001',public.fn_warehouse_for('factory_consumables'),
  2,'قطعة',10,'factory','purchase','e5310000-0000-0000-0000-000000000001',
  '11111111-1111-1111-1111-111111111111'),
 ('e5320000-0000-0000-0000-000000000002',current_date,'receipt','in',
  'e5300000-0000-0000-0000-000000000002',public.fn_warehouse_for('factory_consumables'),
  2,'قطعة',10,'factory','purchase','e5310000-0000-0000-0000-000000000002',
  '11111111-1111-1111-1111-111111111111');

insert into public.financial_transactions
  (id,account_id,transaction_date,direction,amount,description,source_type,source_id,created_by)
values
 ('e5330000-0000-0000-0000-000000000001',
  (select id from public.financial_accounts order by code limit 1),
  current_date,'out',10,'purchase paid-now test','purchase',
  'e5310000-0000-0000-0000-000000000001','11111111-1111-1111-1111-111111111111'),
 ('e5330000-0000-0000-0000-000000000002',
  (select id from public.financial_accounts order by code limit 1),
  current_date,'out',10,'purchase paid-now rollback test','purchase',
  'e5310000-0000-0000-0000-000000000002','11111111-1111-1111-1111-111111111111');

select lives_ok(
  $$ select public.rpc_void_purchase(
    'e5310000-0000-0000-0000-000000000001',
    'تصحيح شراء','purchase-void-regression') $$$,
  'purchase void succeeds while stock remains in the original warehouse');

select is(
  (select status from public.purchases where id='e5310000-0000-0000-0000-000000000001'),
  'void','purchase is marked void');

select is(
  (select count(*)::text from public.inventory_transactions where reverses_id='e5320000-0000-0000-0000-000000000001'),
  '1','purchase creates one exact stock reversal');

select is(
  (select round(sum(case when direction='in' then quantity else -quantity end),3)::text
     from public.inventory_transactions
    where item_id='e5300000-0000-0000-0000-000000000001'
      and warehouse_id=public.fn_warehouse_for('factory_consumables')
      and ownership='factory'),
  '0.000','voided purchase returns its original warehouse balance to zero');

select is(
  (select count(*)::text from public.financial_transactions where reverses_id='e5330000-0000-0000-0000-000000000001'),
  '1','purchase reverses the paid-now cash movement');

select is(
  (select direction from public.financial_transactions where reverses_id='e5330000-0000-0000-0000-000000000001'),
  'in','purchase cash reversal is an inflow');

select lives_ok(
  $$ select public.rpc_void_purchase(
    'e5310000-0000-0000-0000-000000000001',
    'تصحيح شراء','purchase-void-regression') $$$,
  'same purchase void key replays safely');

select is(
  (select count(*)::text from public.inventory_transactions where reverses_id='e5320000-0000-0000-0000-000000000001'),
  '1','purchase replay does not duplicate stock reversal');

select throws_ok(
  $$ select public.rpc_void_purchase(
    'e5310000-0000-0000-0000-000000000001',
    'محاولة ثانية','purchase-void-regression-2') $$$,
  'P0001',null,'a second purchase void with a different key is rejected');

-- Consume the second purchase's full quantity from the original warehouse.
insert into public.inventory_transactions
  (transaction_date,txn_type,direction,item_id,warehouse_id,quantity,unit,unit_cost,
   ownership,source_type,notes,created_by)
values
  (current_date,'issue','out','e5300000-0000-0000-0000-000000000002',
   public.fn_warehouse_for('factory_consumables'),2,'قطعة',10,
   'factory','manual','consume stock before purchase void',
   '11111111-1111-1111-1111-111111111111');

select throws_ok(
  $$ select public.rpc_void_purchase(
    'e5310000-0000-0000-0000-000000000002',
    'إلغاء بعد الصرف','purchase-void-stock-short') $$$,
  'P0001',null,'purchase void is blocked when stock is no longer available');

select is(
  (select status from public.purchases where id='e5310000-0000-0000-0000-000000000002'),
  'active','failed stock reversal leaves the purchase active');

select is(
  (select count(*)::text from public.inventory_transactions
    where source_type='reversal' and source_id='e5310000-0000-0000-0000-000000000002'),
  '0','failed purchase void creates no partial stock reversal');

select is(
  (select count(*)::text from public.financial_transactions
    where reverses_id='e5330000-0000-0000-0000-000000000002'),
  '0','failed purchase void creates no partial cash reversal');

select n,label,detail from tap.results where not ok;
select * from finish();
rollback;
