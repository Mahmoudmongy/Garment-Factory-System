-- Concurrency: racing credit notes must not over-credit one invoice.
--
-- rpc_create_credit_note reads what an invoice still owes, compares it with the
-- requested credit, then writes. Two sessions reaching the read together both
-- see the full amount due and both pass. Measured before the invoice row was
-- locked FOR UPDATE: 2 of 8 parallel credits of 100 landed on an invoice that
-- owed 100, leaving it at 200 credited.
--
-- Driven by tools/run_concurrency_local.sh: this file builds the fixture, and one
-- session per parallel attempt runs 005_credit_note_race.session.sql.
\set ON_ERROR_STOP on

select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

delete from public.credit_notes       where customer_id = '20000000-0000-0000-0000-000000000002';
delete from public.payment_allocations where invoice_id = '40000000-0000-0000-0000-000000000001';
delete from public.customer_payments  where customer_id = '20000000-0000-0000-0000-000000000002';
delete from public.invoices           where id = '40000000-0000-0000-0000-000000000001';
delete from public.customers          where id = '20000000-0000-0000-0000-000000000002';

insert into public.customers (id, code, name)
values ('20000000-0000-0000-0000-000000000002', 'RACEC1', 'عميل سباق');

insert into public.invoices (id, code, customer_id, invoice_date, subtotal, notes, status)
values ('40000000-0000-0000-0000-000000000001', 'RACE-1',
        '20000000-0000-0000-0000-000000000002', current_date, 100, 'race', 'active');
