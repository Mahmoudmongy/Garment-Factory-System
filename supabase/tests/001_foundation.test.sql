-- Foundation: permission catalogue, the superuser rule, and the idempotency guard.
--
-- These are the guarantees every other RPC leans on. If has_permission starts
-- answering wrongly, every write in the app is wrong in a way no screen would
-- show, so they are asserted before anything else.
--
-- Note on throws_ok: fn_raise puts the error code in the exception DETAIL and a
-- human message in MESSAGE, and the shim's throws_ok matches MESSAGE. So these
-- assertions quote the message, not the code.
begin;
select plan(22);

-- The admin holds the `admin` role, which is a superuser flag: it answers true
-- for codes that do not exist. That is deliberate, not an oversight.
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select ok((select count(*) from public.permissions) >= 60,
  'permission catalogue has at least 60 codes');

select is(public.has_permission('production.order.create'), true,
  'admin holds a real permission');

select is(public.has_permission('nonexistent.code'), true,
  'admin is a wildcard: even unknown codes answer true');

select is(public.has_permission(null), true,
  'a null code answers true for a superuser (existing behaviour)');

-- The foreman is the control group: a normal role must say no.
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';

select is(public.has_permission('production.order.create'), false,
  'foreman cannot create production orders');

select is(public.has_permission('production.receive'), true,
  'foreman can receive work');

select is(public.has_permission('nonexistent.code'), false,
  'an unknown code is false for a normal role');

select is(public.has_permission(null), false,
  'a null code is false for a normal role');

-- No claims at all is the anonymous case. It must not fall through to admin.
set local request.jwt.claims = '{}';
select is(public.has_permission('production.order.create'), false,
  'an unauthenticated caller holds no permissions');

-- ---------------------------------------------------------------- idempotency
-- fn_replay is what makes a retried form submission safe. Two properties matter:
-- the same key with the same payload returns the stored answer, and the same key
-- with a different payload is refused instead of silently overwriting.

select is(public.fn_replay('test_fn', null, 'hash-a'), null,
  'a null key is never replayed');

select is(public.fn_replay('test_fn', '', 'hash-a'), null,
  'an empty key is never replayed');

select is(public.fn_replay('test_fn', 'never-used', 'hash-a'), null,
  'an unseen key is not a replay');

-- The suite must be re-runnable: a leftover row from an interrupted run would
-- otherwise collide on the primary key and abort the whole transaction.
delete from public.rpc_idempotency where fn in ('test_fn', 'other_fn');
insert into public.rpc_idempotency (fn, key, request_hash, result)
values ('test_fn', 'k1', 'hash-a', '{"ok":true}'::jsonb);

select is(public.fn_replay('test_fn', 'k1', 'hash-a'), '{"ok":true}'::jsonb,
  'same key and same payload returns the stored result');

select throws_ok(
  $$ select public.fn_replay('test_fn', 'k1', 'hash-b') $$,
  'P0001', 'the same key was already used with different data',
  'same key with different payload is refused, not overwritten');

select is(public.fn_replay('other_fn', 'k1', 'hash-a'), null,
  'keys are scoped per function, not global');

-- ---------------------------------------------------------------- error shape
-- Every RPC raises through fn_raise, which carries a stable code in the DETAIL
-- field. The UI keys on that code, so both halves of the shape are asserted.
do $$
declare v_code text; v_msg text;
begin
  begin
    perform public.fn_raise('E_TEST', 'a test message');
  exception when others then
    get stacked diagnostics v_msg = message_text, v_code = pg_exception_detail;
  end;
  perform public.is(v_msg, 'a test message', 'fn_raise puts the message in MESSAGE');
  perform public.is(v_code, 'E_TEST', 'fn_raise puts the code in DETAIL');
end $$;

-- fn_require is the guard every RPC opens with, so both branches matter.
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';
select throws_ok(
  $$ select public.fn_require('production.order.create') $$,
  'P0001', 'missing permission production.order.create',
  'fn_require refuses a permission the caller lacks, naming it');

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select lives_ok(
  $$ select public.fn_require('production.order.create') $$,
  'fn_require passes silently when the caller holds the permission');

-- ---------------------------------------------------------------- reference data
select ok((select count(*) from public.roles) >= 3,
  'the reference roles are seeded');

select ok((select count(*) from public.workflow_templates where is_default) = 1,
  'exactly one workflow template is the default');

select ok(exists (select 1 from public.financial_accounts),
  'the chart of accounts is seeded');

select * from finish();
rollback;
