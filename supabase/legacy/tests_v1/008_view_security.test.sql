-- View security: a view must not be a way around the policies on the tables under it.
--
-- 0021 and 0022 redefined several views with `create or replace view`, which drops
-- the reloptions and silently turned off security_invoker. Every money view then
-- ran as its owner and a foreman could read payroll and cash balances. 0023 repairs
-- the flag; these assertions stop it from regressing a third time.
--
-- RLS is bypassed for the superuser the runner connects as, so every scoped
-- assertion switches the session role as well as the JWT. set local keeps both
-- inside this transaction, so the suite stays re-runnable.
begin;
select plan(12);

-- ---------------------------------------------------------------- the flag itself
select is(
  (select count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'v'
      and not coalesce(c.reloptions::text like '%security_invoker=true%', false)),
  0,
  'every view in public runs with security_invoker');

-- ---------------------------------------------------------------- fixtures
-- seed_base carries logins but no business data, so give the scopes something to
-- hide: a received assignment puts a wage on the payroll view.
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

create temp table _fx as
  select (public.rpc_create_employee('صنايعي أمن', 'worker', 'خياط') ->> 'id')::uuid as emp;
grant select on _fx to authenticated;

insert into public.work_assignments
  (bundle_id, order_id, stage_code, employee_id, quantity, piece_rate,
   wage_amount, received_at)
select b.id, b.order_id, b.code, (select emp from _fx), 10, 25, 250, now()
  from (select b.id, b.order_id, s.code
          from public.bundles b
          join public.production_order_stages s on s.order_id = b.order_id
         limit 1) b;

select public.rpc_post_cash(
  (select id from public.financial_accounts order by code limit 1),
  500, 'capital', 'أمانة اختبار');

-- ---------------------------------------------------------------- as a foreman
set local role authenticated;
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';

select is(
  (select count(*)::int from public.v_account_balances),
  0,
  'a foreman reads no cash or bank balances');

select is(
  (select count(*)::int from public.financial_transactions),
  0,
  'a foreman reads no ledger rows');

select is(
  (select count(*)::int from public.financial_accounts),
  0,
  'a foreman reads no accounts');

select is(
  (select count(*)::int from public.v_customer_accounts),
  0,
  'a foreman reads no customer receivables');

-- The staff list is fine; the pay on it is not.
select is(
  (select count(*)::int from public.v_workers where can_see_pay),
  0,
  'a foreman sees no payroll figures');

select is(
  (select count(*)::int from public.v_workers where remaining_due is not null),
  0,
  'remaining_due is masked, not zeroed');

select ok(
  (select count(*) from public.v_workers) > 0,
  'a foreman still sees the worker names he needs for assignments');

select is(
  (select count(*)::int from public.audit_log),
  0,
  'a foreman reads no audit log');

-- ---------------------------------------------------------------- as the admin
reset role;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select ok(
  (select count(*) from public.v_workers where can_see_pay) > 0,
  'an administrator sees payroll');

select ok(
  (select count(*) from public.financial_transactions) > 0,
  'an administrator reads the ledger');

select ok(
  (select count(*) from public.v_account_balances) > 0,
  'an administrator reads balances');

select * from finish();
rollback;
