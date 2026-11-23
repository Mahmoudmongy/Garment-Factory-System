-- Concurrency: racing stock issues must not drive a balance negative.
--
-- rpc_issue_supplies reads the balance, checks the line fits, then writes the
-- movement. The balance is a sum over many rows, so there is no row to lock and
-- the check is only safe if the read is serialized. Measured before the
-- (item, owner) advisory lock existed: 20 parallel issues of 10 against 100 on
-- hand produced 17 successes and left the balance at -70.
--
-- Driven by tools/run_concurrency_local.sh: this file seeds 100 on hand and one
-- session per parallel attempt runs 006_stock_issue_race.session.sql.
\set ON_ERROR_STOP on

select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

create schema if not exists tests;
create table if not exists tests.cc (k text primary key, v text);
truncate tests.cc;

insert into tests.cc values ('item', 'cccccccc-0000-0000-0000-000000000001');

delete from public.inventory_transactions where idempotency_key like 'race-stk-%';

-- Exactly 100 on hand, so only 10 issues of 10 may succeed.
insert into public.inventory_transactions
  (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
   ownership, source_type, idempotency_key)
values (current_date, 'receipt', 'in', 'cccccccc-0000-0000-0000-000000000001',
        public.fn_warehouse_for('factory_consumables'), 100, 'متر',
        'factory', 'opening', 'race-stk-seed');
