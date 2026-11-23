-- Concurrency: two withdrawals must not both pass the same balance check.
--
-- fn_assert_funds is the single gate every money-out RPC goes through. Before
-- 0033 it read the account balance and returned, leaving the caller to insert
-- afterwards — so two sessions could read the same healthy balance and both
-- proceed. Measured on this database: 50,000 on hand with allow_negative =
-- false, two concurrent withdrawals of 40,000, both accepted, balance -30,000.
--
-- Driven by tools/run_concurrency_local.sh: this file builds the fixture, and one
-- session per parallel attempt runs 008_fund_check_race.session.sql.
\set ON_ERROR_STOP on

select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

delete from public.expenses where description like 'RACEFUND%';
delete from public.financial_transactions where account_id = '99990000-0000-0000-0000-000000000001';
delete from public.financial_accounts where id = '99990000-0000-0000-0000-000000000001';
delete from public.expense_categories where code = 'RACEFUNDCAT';

insert into public.expense_categories (code, name_ar, is_overhead)
values ('RACEFUNDCAT', 'بند سباق', true);

-- 50,000 opening, overdraft forbidden: exactly one 40,000 withdrawal fits.
insert into public.financial_accounts
  (id, code, name, account_type, opening_balance, allow_negative)
values ('99990000-0000-0000-0000-000000000001', 'RACEFUND',
        'حساب سباق', 'cash', 50000, false);
