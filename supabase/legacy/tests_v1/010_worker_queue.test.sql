-- The worker's queue: what a worker is offered, and in what order.
--
-- The queue is the feature that makes the floor self-service, so the assertions
-- here are the rules the floor depends on: work appears the moment it is cut, a
-- stage is hidden until its predecessors are received, a worker only sees their
-- own craft, and a bundle can be held by one person only. The last block proves
-- the hand-back works, because a queue that can only hand out work would pass a
-- suite of refusals and still be useless.
begin;
select plan(37);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- fixtures
select public.rpc_create_customer('عميل الطابور', null, 'T');

create temp table _emps as
  select (public.rpc_create_employee('خياط اللياقات', 'worker', 'خياط') ->> 'id')::uuid as collar_emp,
         (public.rpc_create_employee('عامل التجميع', 'worker', 'خياط') ->> 'id')::uuid as asm_emp;
grant select on _emps to authenticated;

create temp table _po as
  select (public.rpc_create_production_order(
            (select id from public.customers where operating_letter = 'T'),
            'قميص طابور', 40, 60,
            'aaaaaaaa-0000-0000-0000-000000000001',
            current_date + 5, null)) as r;

select public.rpc_execute_cutting(
  (select id from public.production_orders where code = 'PO0001'),
  '[{"colour":"أبيض","size":"M","quantity":40}]'::jsonb, 20, null, null, true);

-- Two workers with different crafts, so the filter is observable.
update public.employees set craft_stages = '{collar}'
 where id = (select collar_emp from _emps);
update public.employees set craft_stages = '{assembly}'
 where id = (select asm_emp from _emps);

-- Claiming and submitting read the caller's own employee link, so the worker
-- assertions need a real login attached to that employee.
insert into auth.users (id, email) values
  ('aaaaaaaa-0000-0000-0000-000000000011', 'wq1@factory.internal'),
  ('aaaaaaaa-0000-0000-0000-000000000012', 'wq2@factory.internal');

select public.rpc_create_profile(
  'aaaaaaaa-0000-0000-0000-000000000011', 'wq1', 'خياط اللياقات',
  (select collar_emp from _emps), array['worker']);
select public.rpc_create_profile(
  'aaaaaaaa-0000-0000-0000-000000000012', 'wq2', 'عامل التجميع',
  (select asm_emp from _emps), array['worker']);

-- ---------------------------------------------------------------- what appears
select is(
  (select count(*)::int from public.fn_worker_queue((select collar_emp from _emps))),
  2, 'after cutting, a collar worker is offered both bundles for the collar stage');

select is(
  (select count(*)::int from public.fn_worker_queue((select asm_emp from _emps))),
  0, 'an assembly worker is offered nothing: assembly still waits on its predecessors');

select is(
  (select stage_code from public.fn_worker_queue((select collar_emp from _emps)) limit 1),
  'collar', 'the offered stage is the one the worker is allowed to do');

-- Chest and back have no dependencies, so they are ready alongside the collar.
select is(
  (select count(distinct r.stage_code)::int from public.v_stage_readiness r
    where r.can_start and r.waiting_on is null
      and r.bundle_id = (select id from public.bundles order by code limit 1)),
  3, 'three stages have no dependencies: collar, chest and back');

select is(
  (select array_length(r.waiting_on, 1) from public.v_stage_readiness r
    where r.stage_code = 'assembly'
      and r.bundle_id = (select id from public.bundles order by code limit 1)),
  3, 'assembly reports the three stages it is waiting on');

-- ---------------------------------------------------------------- the queue is ordered
select ok(
  (select bool_and(cut_date <= lead_cut) from (
     select cut_date, lead(cut_date) over (order by cut_date, bundle_code) as lead_cut
       from public.fn_worker_queue((select collar_emp from _emps))) x),
  'the queue is ordered oldest cut first');

-- ---------------------------------------------------------------- claiming
-- From here the caller is the collar worker, because claim and submit read the
-- employee link off their own profile rather than taking it as an argument.
set local request.jwt.claims = '{"sub":"aaaaaaaa-0000-0000-0000-000000000011","role":"authenticated"}';

create temp table _claim as
  select public.rpc_claim_work(
    (select id from public.bundles order by code limit 1), 'collar') as r;
grant select on _claim to authenticated;

select ok((select r ->> 'id' from _claim) is not null, 'a worker can claim a ready stage');

select is(
  (select count(*)::int from public.fn_worker_queue((select collar_emp from _emps))),
  1, 'the claimed bundle leaves that worker''s queue');

select is(
  (select count(*)::int from public.v_stage_readiness r
    where r.bundle_id = (select id from public.bundles order by code limit 1)
      and r.stage_code = 'collar' and r.stage_held),
  1, 'the stage is now held');

-- One bundle, one holder, one stage. The refusal a *worker* sees is the
-- permission wall first: handing work to somebody else is the foreman's job.
select throws_ok(
  $$select public.rpc_assign_bundle(
      (select id from public.bundles order by code limit 1), 'collar',
      (select id from public.employees where name = 'عامل التجميع'))$$,
  'P0001', 'E_PERM — production.assignment.create',
  'a worker cannot assign work to a colleague');

-- The uniqueness itself is enforced underneath: even the foreman cannot put a
-- second open assignment on a stage somebody is already holding.
reset role;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$select public.rpc_assign_bundle(
      (select id from public.bundles order by code limit 1), 'collar',
      (select id from public.employees where name = 'عامل التجميع'))$$,
  '23505', null,
  'a stage that is already held cannot be assigned a second time');

set local request.jwt.claims = '{"sub":"aaaaaaaa-0000-0000-0000-000000000011","role":"authenticated"}';

-- ---------------------------------------------------------------- dependency gating
select throws_ok(
  $$select public.rpc_claim_work(
      (select id from public.bundles order by code limit 1), 'assembly')$$,
  'P0001', 'E_STAGE_NOT_YOUR_CRAFT — assembly',
  'a collar worker cannot claim assembly, even if it were ready');

-- Dropping the craft list isolates the dependency rule from the craft rule.
reset role;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
update public.employees set craft_stages = '{}'
 where id = (select collar_emp from _emps);

set local request.jwt.claims = '{"sub":"aaaaaaaa-0000-0000-0000-000000000011","role":"authenticated"}';

select throws_ok(
  $$select public.rpc_claim_work(
      (select id from public.bundles order by code limit 1), 'assembly')$$,
  'P0001', 'E_STAGE_NOT_READY — assembly',
  'assembly is refused while its predecessors are unfinished');

-- ---------------------------------------------------------------- hand-back
create temp table _asg as
  select (select r ->> 'id' from _claim)::uuid as id;
grant select on _asg to authenticated;

-- The worker reports; the stage is still open until the foreman receives.
select is(
  (public.rpc_submit_work((select id from _asg), 20, 0, 0, null) ->> 'ok')::boolean,
  true, 'the worker can submit what came out');

select is(
  (select submitted_accepted from public.work_assignments where id = (select id from _asg)),
  20::numeric, 'the worker''s own count is recorded');

select is(
  (select count(*)::int from public.v_stage_readiness r
    where r.bundle_id = (select id from public.bundles order by code limit 1)
      and r.stage_code = 'collar' and r.stage_done),
  0, 'submitting alone does not close the stage — only the foreman''s receipt does');

select throws_ok(
  $$select public.rpc_submit_work((select id from _asg), 20, 0, 0, null)$$,
  'P0001', 'E_ALREADY_SUBMITTED',
  'the same work cannot be submitted twice');

-- The foreman receives it, which is what finally closes the stage.
reset role;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select public.rpc_receive_work((select id from _asg), 20, 0, 0, null);

select is(
  (select count(*)::int from public.v_stage_readiness r
    where r.bundle_id = (select id from public.bundles order by code limit 1)
      and r.stage_code = 'collar' and r.stage_done),
  1, 'the foreman''s receipt closes the stage');

select is(
  (select wage_amount from public.work_assignments where id = (select id from _asg)),
  '0.00'::numeric, 'wages accrue on receipt, not on submission, and no rate is set here');

-- ---------------------------------------------------------------- craft filter
-- Both bundles are still waiting on chest: the collar receipt only closed the
-- collar, and chest never depended on it.
update public.employees set craft_stages = '{chest}'
 where id = (select collar_emp from _emps);

select is(
  (select count(*)::int from public.fn_worker_queue((select collar_emp from _emps))),
  2, 'a worker who switched craft sees the new stage on both remaining bundles');

select is(
  (select count(*)::int from public.fn_worker_queue((select collar_emp from _emps))
    where stage_code = 'collar'),
  0, 'the stage they used to do is no longer offered once it leaves their craft list');

select is(
  (select bool_and(stage_code = 'chest') from public.fn_worker_queue((select collar_emp from _emps))),
  true, 'nothing outside the craft list is offered');

-- An empty craft list means "any stage", as 0024 defined it.
update public.employees set craft_stages = '{}'
 where id = (select collar_emp from _emps);

select ok(
  (select count(*) from public.fn_worker_queue((select collar_emp from _emps))) >= 1,
  'an empty craft list offers every ready stage');

-- ---------------------------------------------------------------- scan resolution
select is(
  (public.rpc_scan_bundle((select code from public.bundles order by code limit 1)) ->> 'order_id')::uuid,
  (select order_id from public.bundles order by code limit 1),
  'the scan tells the screen which order to link back to');

select is(
  (public.rpc_scan_bundle((select code from public.bundles order by code limit 1)) ->> 'bundle_id')::uuid,
  (select id from public.bundles order by code limit 1),
  'a bare bundle code resolves to its bundle');

select is(
  (public.rpc_scan_bundle((select barcode from public.bundles order by code limit 1)) ->> 'bundle_id')::uuid,
  (select id from public.bundles order by code limit 1),
  'the bundle barcode resolves to the same bundle');

select is(
  (public.rpc_scan_bundle((select first_code from public.v_bundles order by code limit 1)) ->> 'bundle_id')::uuid,
  (select id from public.bundles order by code limit 1),
  'a piece code resolves to the bundle that holds it');

select throws_ok(
  $$select public.rpc_scan_bundle('NOPE0000')$$,
  'P0001', 'E_BUNDLE_NOT_FOUND — NOPE0000',
  'an unknown code is refused with a readable error');

select throws_ok(
  $$select public.rpc_scan_bundle('')$$,
  'P0001', 'E_CODE_REQUIRED',
  'an empty scan is refused');

-- ---------------------------------------------------------------- pay basis
create temp table _sal as
  select (public.rpc_create_employee('موظف مرتب', 'operations', 'مشرف') ->> 'id')::uuid as id;
grant select on _sal to authenticated;

select is(
  public.fn_pay_basis((select id from _sal)), 'piece',
  'with no pay terms a person defaults to piece work');

insert into public.employee_pay_terms (employee_id, stage_key, piece_rate, monthly_salary, pay_basis)
values ((select id from _sal), null, 0, 8000, 'monthly');

select is(
  public.fn_pay_basis((select id from _sal)), 'monthly',
  'a monthly basis is honoured');

insert into public.employee_pay_terms (employee_id, stage_key, piece_rate, weekly_salary, pay_basis)
values ((select id from _sal), null, 0, 2000, 'weekly');

select is(
  public.fn_pay_basis((select id from _sal)), 'weekly',
  'the newest term wins when somebody switches basis');

-- The RPC is the only path the UI uses, so it has to carry the same rules.
select is(
  (public.rpc_set_pay_terms((select id from _sal), 'weekly', 2500) ->> 'basis'),
  'weekly', 'the pay terms RPC accepts a weekly salary');

select is(
  public.fn_pay_summary((select id from _sal)) ->> 'weekly_salary',
  '2500.00', 'the weekly amount is stored where the summary reads it');

select is(
  public.fn_pay_summary((select id from _sal)) ->> 'monthly_salary',
  '0.00', 'switching to weekly clears the monthly figure, so nobody is paid twice');

select throws_ok(
  $$select public.rpc_set_pay_terms((select id from _sal), 'hourly', 10)$$,
  'P0001', 'E_PAY_BASIS_INVALID — hourly',
  'an unknown pay basis is refused');

select throws_ok(
  $$select public.rpc_set_pay_terms((select id from _sal), 'monthly', 8000, 'collar')$$,
  'P0001', 'E_SALARY_HAS_NO_STAGE — collar',
  'a salary cannot be attached to one stage');

select * from finish();
rollback;
