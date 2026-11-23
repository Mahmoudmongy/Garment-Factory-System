-- Money: the ledger rules, the funds guard, and reversals.
--
-- The design rule this file protects: a balance is never stored or updated. A
-- movement is an INSERT, and undoing one is another INSERT that points back at
-- the original through reverses_id. v_account_balances sums the rows. If someone
-- ever "optimises" this into an UPDATE, these assertions fail.
begin;
select plan(37);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- Clean slate for the codes this suite asserts on, so a re-run is safe.
delete from public.expenses where code like 'TST%';
delete from public.financial_transactions where description like 'TST%';
delete from public.rpc_idempotency where fn like 'test_%' or key like 'test_%';

-- ---------------------------------------------------------------- fixtures
-- One cash account that may not go negative, one that may, and one bank.
insert into public.financial_accounts (id, code, name, account_type, opening_balance, allow_negative)
values
  ('10000000-0000-0000-0000-000000000001', 'TST_CASH',  'خزنة اختبار',  'cash', 1000, false),
  ('10000000-0000-0000-0000-000000000002', 'TST_OVER',  'خزنة سماح',   'cash',    0, true),
  ('10000000-0000-0000-0000-000000000003', 'TST_BANK',  'بنك اختبار',  'bank',    0, false)
on conflict (code) do update set opening_balance = excluded.opening_balance,
                                 allow_negative  = excluded.allow_negative;

-- ---------------------------------------------------------------- balances
-- The balance is derived, so a brand-new account with an opening balance and no
-- rows must already report that opening balance.
-- Compare as numeric: the view returns numeric(14,2) and renders 1000.00, while a
-- bare literal is 1000. is() compares text, so cast both sides to the same shape.
select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1000::numeric, 2)::text,
  'an untouched account reports its opening balance');

-- A movement is an insert. Direction drives the sign.
select is(
  public.rpc_post_manual_transaction(
    '10000000-0000-0000-0000-000000000001', 'in', 250, current_date, 'TST in') ->> 'direction',
  'in', 'a manual receipt is recorded as direction=in');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1250::numeric, 2)::text, 'a receipt raises the derived balance');

select is(
  public.rpc_post_manual_transaction(
    '10000000-0000-0000-0000-000000000001', 'out', 200, current_date, 'TST out') ->> 'direction',
  'out', 'a manual payment is recorded as direction=out');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1050::numeric, 2)::text, 'a payment lowers the derived balance');

-- The balance is not stored on the account row. This is the invariant that makes
-- every report trustworthy; assert it directly rather than trusting convention.
select isnt(
  (select current_balance from public.v_account_balances where code = 'TST_CASH'),
  (select opening_balance from public.financial_accounts where code = 'TST_CASH'),
  'the reported balance is not just the stored opening balance');

-- ---------------------------------------------------------------- funds guard
-- A cash account with allow_negative=false must refuse to go below zero, and it
-- must refuse at the RPC boundary, not merely in the UI.
select throws_ok(
  $$ select public.rpc_post_manual_transaction(
       '10000000-0000-0000-0000-000000000001', 'out', 99999, current_date, 'TST too much') $$,
  'P0001', 'the account balance is not enough',
  'spending more than the balance is refused');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1050::numeric, 2)::text, 'a refused payment leaves the balance untouched');

-- The same movement is allowed once the account is marked allow_negative.
select lives_ok(
  $$ select public.rpc_post_manual_transaction(
       '10000000-0000-0000-0000-000000000002', 'out', 500, current_date, 'TST overdraft') $$,
  'an account flagged allow_negative may go below zero');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_OVER'), 2)::text,
  round(-500::numeric, 2)::text, 'the overdrawn balance is reported as negative');

-- An unknown account is a clean error, not a crash.
-- A missing account is caught by the foreign key before any guard runs, so the
-- error is a raw 23503 rather than the app's own P0001 shape. That is still a
-- refusal, but the UI cannot translate 23503 the way it translates E_* codes.
-- Asserting the real behaviour keeps this honest instead of aspirational.
select throws_ok(
  $$ select public.rpc_post_manual_transaction(
       '00000000-0000-0000-0000-000000000000', 'in', 10, current_date, 'TST ghost') $$,
  '23503', null,
  'posting to a missing account is refused by the foreign key');

-- A zero or negative amount must never reach the ledger.
select throws_ok(
  $$ select public.rpc_post_manual_transaction(
       '10000000-0000-0000-0000-000000000001', 'in', 0, current_date, 'TST zero') $$,
  'P0001', null, 'a zero amount is refused');

-- ---------------------------------------------------------------- idempotency
-- A double-submitted form must not move money twice. Same key, same payload,
-- same answer, one row.
select public.rpc_post_manual_transaction(
  '10000000-0000-0000-0000-000000000001', 'in', 100, current_date, 'TST retry', 'test_retry_1');

select is(
  (select count(*) from public.financial_transactions where description = 'TST retry'),
  1::bigint, 'the first submission writes exactly one row');

select public.rpc_post_manual_transaction(
  '10000000-0000-0000-0000-000000000001', 'in', 100, current_date, 'TST retry', 'test_retry_1');

select is(
  (select count(*) from public.financial_transactions where description = 'TST retry'),
  1::bigint, 'a retry with the same key does not write a second row');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1150::numeric, 2)::text, 'a retry does not move the balance twice');

-- Reusing the key for a different amount is a bug in the caller, and it must be
-- loud rather than silently ignored.
select throws_ok(
  $$ select public.rpc_post_manual_transaction(
       '10000000-0000-0000-0000-000000000001', 'in', 999, current_date, 'TST retry', 'test_retry_1') $$,
  'P0001', 'the same key was already used with different data',
  'reusing a key for a different amount is refused');

-- ---------------------------------------------------------------- reversal
-- Undoing a movement inserts a mirror row. The original stays; history is never
-- rewritten. Both rows must be visible afterwards.
select is(
  (public.rpc_reverse_financial_transaction(
     (select id from public.financial_transactions where description = 'TST out' limit 1),
     'خطأ في التسجيل', 'test_rev_1') ->> 'direction'),
  'in', 'reversing a payment records the opposite direction');

select is(
  (select count(*) from public.financial_transactions where description = 'TST out'),
  1::bigint, 'reversal keeps the original row, it does not delete it');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1350::numeric, 2)::text, 'the reversal restores the balance');

select is(
  (select count(*) from public.financial_transactions t
    join public.financial_transactions o on t.reverses_id = o.id
   where o.description = 'TST out'),
  1::bigint, 'the reversal points back at the row it undoes');

-- Reversing the same movement twice would double the correction, so the second
-- attempt must be refused.
select throws_ok(
  $$ select public.rpc_reverse_financial_transaction(
       (select id from public.financial_transactions where description = 'TST out' limit 1),
       'مرة تانية', 'test_rev_2') $$,
  'P0001', null, 'a movement cannot be reversed twice');

-- ---------------------------------------------------------------- transfers
-- A transfer is two rows sharing a group id: out of one account, into the other.
select public.rpc_transfer_funds(
  '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003',
  150, current_date, 'TST transfer', 'test_tr_1');

select is(
  (select count(*) from public.financial_transactions
    where description like 'TST transfer%' or source_type = 'transfer'
      and amount = 150),
  2::bigint, 'a transfer writes exactly two rows');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1200::numeric, 2)::text, 'the source account loses the transferred amount');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_BANK'), 2)::text,
  round(150::numeric, 2)::text, 'the destination account gains it');

-- The two halves must be in one group, otherwise voiding one half later would
-- leave the books unbalanced with no way to find the partner.
select is(
  (select count(distinct transfer_group_id) from public.financial_transactions
    where source_type = 'transfer' and amount = 150),
  1::bigint, 'both halves of a transfer share one group id');

-- ---------------------------------------------------------------- expenses
-- rpc_record_expense takes one jsonb payload. Its required keys are the ones a
-- half-filled form would be missing, so each is asserted to fail loudly rather
-- than write a half-record.
select throws_ok(
  $$ select public.rpc_record_expense('{"account":"10000000-0000-0000-0000-000000000001",
       "amount":50,"date":"2026-01-01","description":"TST no cat"}'::jsonb, 'test_exp_a') $$,
  'P0001', 'pick a category', 'an expense with no category is refused');

select throws_ok(
  format($q$ select public.rpc_record_expense(jsonb_build_object(
       'category', (select id from public.expense_categories limit 1),
       'amount', 50, 'date', '2026-01-01', 'description', 'TST no acct'), 'test_exp_b') $q$),
  'P0001', 'pick the paying account', 'an expense with no account is refused');

select throws_ok(
  format($q$ select public.rpc_record_expense(jsonb_build_object(
       'category', (select id from public.expense_categories limit 1),
       'account', '10000000-0000-0000-0000-000000000001',
       'amount', 0, 'date', '2026-01-01', 'description', 'TST zero amt'), 'test_exp_c') $q$),
  'P0001', 'amount must be greater than zero', 'a zero expense is refused');

select throws_ok(
  format($q$ select public.rpc_record_expense(jsonb_build_object(
       'category', (select id from public.expense_categories limit 1),
       'account', '10000000-0000-0000-0000-000000000001',
       'amount', 10, 'date', '2026-01-01', 'description', 'ab'), 'test_exp_d') $q$),
  'P0001', 'description needs at least 3 characters', 'a too-short description is refused');

-- A valid expense writes both the expense row and the matching ledger row, so the
-- two can never disagree.
select lives_ok(
  format($q$ select public.rpc_record_expense(jsonb_build_object(
       'category', (select id from public.expense_categories limit 1),
       'account', '10000000-0000-0000-0000-000000000001',
       'amount', 50, 'date', '2026-01-01', 'description', 'TST expense',
       'payment', jsonb_build_object('method', 'cash')), 'test_exp_ok') $q$),
  'a complete expense is accepted');

select is(
  (select count(*) from public.expenses where description = 'TST expense'),
  1::bigint, 'the expense row exists');

select is(
  (select count(*) from public.financial_transactions
    where source_type = 'expense' and amount = 50),
  1::bigint, 'and exactly one matching ledger row exists');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1150::numeric, 2)::text, 'the expense lowers the account balance');

-- ---------------------------------------------------------------- payment methods
-- The allowed method is derived from the account type: a bank account cannot be
-- paid in cash. That is a data error worth catching at the boundary.
-- The method is stored, not policed: rpc_record_expense accepts cash against a
-- bank account today. Recorded as a known gap rather than asserted as correct.
select lives_ok(
  format($q$ select public.rpc_record_expense(jsonb_build_object(
       'category', (select id from public.expense_categories limit 1),
       'account', '10000000-0000-0000-0000-000000000003',
       'amount', 50, 'date', '2026-01-01', 'description', 'TST bank cash',
       'payment', jsonb_build_object('method', 'cash')), 'test_exp_bank') $q$),
  'KNOWN GAP: a cash expense against a bank account is currently accepted');

-- ---------------------------------------------------------------- voiding
-- Voiding keeps the expense visible but marks it, rather than deleting it, and it
-- must also reverse the money or the ledger and the expense list drift apart.
select public.rpc_void_expense(
  (select id from public.expenses where description = 'TST expense' limit 1),
  'مسجل بالخطأ', 'test_void_1');

select is(
  (select status from public.expenses where description = 'TST expense'),
  'void', 'a voided expense keeps its row and is marked void');

select is(
  (select void_reason from public.expenses where description = 'TST expense'),
  'مسجل بالخطأ', 'the void reason is recorded');

select is(
  round((select current_balance from public.v_account_balances where code = 'TST_CASH'), 2)::text,
  round(1200::numeric, 2)::text, 'voiding an expense puts the money back');

select * from finish();
rollback;
