-- A worker who was paid more than he earned used to show a zero balance, and the
-- screens rebuilt his wage as "balance + paid" — so the payment itself was
-- reported as earnings. The balance is signed now, and the wage is honest.
begin;
select plan(2);

insert into public.financial_accounts (code, name) values ('TSTNEG_ACC', 'خزنة اختبار');
insert into public.employees (id, code, full_name, status)
values ('e5400000-0000-0000-0000-000000000001', 'TSTNEG_ONE', 'صنايعي اختبار', 'active'),
       ('e5400000-0000-0000-0000-000000000002', 'TSTNEG_TWO', 'صنايعي بلا حركة', 'active');
insert into public.worker_payments (code, employee_id, account_id, amount, status)
values ('TSTNEG_PAY1', 'e5400000-0000-0000-0000-000000000001',
        (select id from public.financial_accounts where code = 'TSTNEG_ACC'), 500, 'active');

select is(public.fn_worker_due('e5400000-0000-0000-0000-000000000001')::text, '-500.00',
  'paying 500 with nothing earned leaves a negative balance, not a zero');

select is(public.fn_worker_due('e5400000-0000-0000-0000-000000000002')::text, '0.00',
  'a worker with no receipts and no payments still owes nothing');

delete from public.worker_payments where code = 'TSTNEG_PAY1';
delete from public.employees where code like 'TSTNEG_%';
delete from public.financial_accounts where code = 'TSTNEG_ACC';

select * from finish();
rollback;
