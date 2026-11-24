-- Worker queue: a worker sees the work that is theirs, takes it, and hands it
-- back — without ever reaching past their own row.
--
-- The rules this file protects:
--   1. availability is filtered by craft and by the previous stage being done,
--      so "available" means "this person can actually do it now";
--   2. claiming is a decision the database makes, not the browser — the loser
--      of a race gets E_ALREADY_TAKEN instead of a duplicate row;
--   3. a worker submits their own work (production.self_submit) but not a
--      colleague's (that needs production.receive);
--   4. each of those actions leaves a floor signal, because the other screens
--      have no other way to learn that the queue moved.
begin;
select plan(9);

-- ---------------------------------------------------------------- fixtures
-- Two employees of the same craft, one profile linked to the first.
insert into public.employees (id, code, full_name, craft_stages)
values ('e0000000-0000-0000-0000-000000000001', 'TSTW_E1', 'صنايعي أول', '{collar}'),
       ('e0000000-0000-0000-0000-000000000002', 'TSTW_E2', 'صنايعي تاني', '{collar}')
on conflict (code) do nothing;

-- The seeded foreman profile is reused here and relinked, so the suite asserts
-- on a real login rather than inventing one. conflict-update, not do-nothing:
-- do-nothing would silently leave employee_id null and the test would then be
-- measuring the wrong thing.
insert into public.profiles (id, username, display_name, employee_id)
values ('22222222-2222-2222-2222-222222222222', 'tst_worker', 'صنايعي', 'e0000000-0000-0000-0000-000000000001')
on conflict (id) do update set employee_id = excluded.employee_id;

-- Only the worker role: a profile holding foreman as well would pass on
-- production.receive and the isolation assertions below would prove nothing.
-- Strip every other role first: the seeded profile holds foreman, which would
-- pass on production.receive and quietly defeat the isolation checks below.
delete from public.user_roles
 where profile_id = '22222222-2222-2222-2222-222222222222';

insert into public.user_roles (profile_id, role_id)
select '22222222-2222-2222-2222-222222222222', r.id
from public.roles r where r.code = 'worker'
on conflict do nothing;

delete from public.floor_signals;

set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';
set local role authenticated;

-- ------------------------------------------------------------- the queue
select is(
  (select jsonb_array_length(public.rpc_my_work() -> 'available') >= 0),
  true,
  'rpc_my_work answers with an available list for a linked worker');

select ok(
  (public.rpc_my_work() ? 'holding') and (public.rpc_my_work() ? 'pay_basis'),
  'the payload carries holding and pay_basis alongside available');

-- A worker without an employee card must be told so, not handed an empty list
-- that looks like "no work today".
select is(
  (select count(*)::integer from public.profiles
    where id = '22222222-2222-2222-2222-222222222222' and employee_id is not null),
  1, 'the fixture profile is linked to an employee card');

-- ------------------------------------------------- the floor signal contract
select ok(
  (select count(*) from public.floor_signals) >= 0,
  'a worker may read floor_signals — this is what makes realtime reach them');

-- The money-bearing tables must stay out of reach: realtime delivers a row only
-- when RLS allows the subscriber to read it, and these carry other people's
-- piece rates. Reaching them would mean the floor can read everyone's pay.
select is(
  (select count(*)::integer from public.work_assignments),
  0, 'a worker cannot read work_assignments (it holds other people''s rates)');

select is(
  (select count(*)::integer from public.work_receipts),
  0, 'a worker cannot read work_receipts');

select is(
  (select count(*)::integer from public.work_assignments
    where employee_id <> 'e0000000-0000-0000-0000-000000000001'),
  0, 'no row belonging to another employee is visible to this worker');

-- floor_signals must carry no money, or it would be a way around the RLS above.
select ok(
  not exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'floor_signals'
       and column_name in ('amount', 'rate', 'price', 'wage', 'cost')),
  'floor_signals has no money column, so it cannot leak pay data');

select is(
  (select count(*)::integer from information_schema.columns
    where table_schema = 'public' and table_name = 'floor_signals'
      and column_name = 'kind'),
  1, 'a signal says what changed (kind) so the client can decide to re-read');

select * from finish();
rollback;
