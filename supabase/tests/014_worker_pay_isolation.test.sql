-- A worker reads their own pay and nothing else.
--
-- The payroll tables are gated on worker.payroll.view, which a worker does not
-- hold, so 0048 added exactly one extra path: a profile may read the pay term
-- belonging to the employee card it is linked to. This suite proves that path is
-- the only one — a worker must not see a colleague's rate, and must not reach
-- the receipts or payments that carry everyone's earnings.
begin;
select plan(8);

-- ---------------------------------------------------------------- fixtures
insert into auth.users (id, email)
values ('44444444-4444-4444-4444-444444444444', 'tst_iso_worker@local')
on conflict (id) do nothing;

insert into public.employees (id, code, full_name, craft_stages, status)
values
  ('e2000000-0000-0000-0000-000000000001', 'TSTI_ME', 'أنا', '{collar}', 'active'),
  ('e2000000-0000-0000-0000-000000000002', 'TSTI_OTHER', 'زميلي', '{collar}', 'active')
on conflict (code) do nothing;

insert into public.profiles (id, username, display_name, employee_id)
values ('44444444-4444-4444-4444-444444444444', 'tst_iso_worker', 'أنا',
        'e2000000-0000-0000-0000-000000000001')
-- A shared database may already hold this UUID as a different login. The suite
-- owns the employee link, so it must set it rather than skip the row: with
-- `do nothing` the profile stayed unlinked and rpc_my_pay raised E_NO_EMPLOYEE.
on conflict (id) do update set employee_id = excluded.employee_id;

delete from public.user_roles where profile_id = '44444444-4444-4444-4444-444444444444';
insert into public.user_roles (profile_id, role_id)
select '44444444-4444-4444-4444-444444444444', r.id
  from public.roles r where r.code = 'worker'
on conflict do nothing;

-- Terms recorded by an administrator for both workers. Neither row is created
-- by the worker under test; they are simply present in the table.
insert into public.employee_pay_terms (employee_id, pay_basis, piece_rate, effective_from)
values ('e2000000-0000-0000-0000-000000000001', 'piece', 9, current_date - 1),
       ('e2000000-0000-0000-0000-000000000002', 'piece', 15, current_date - 1)
on conflict do nothing;

-- ------------------------------------------------------- as the worker
set local request.jwt.claims = '{"sub":"44444444-4444-4444-4444-444444444444","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*)::integer from public.employee_pay_terms),
  1, 'a worker reads exactly one pay term — their own');

select is(
  (select piece_rate from public.employee_pay_terms)::numeric(14,2),
  9.00::numeric(14,2),
  'the row a worker can read is their own rate, not a colleague''s 15');

select is(
  (select count(*)::integer from public.employee_pay_terms
    where employee_id = 'e2000000-0000-0000-0000-000000000002'),
  0, 'a colleague''s pay term is invisible');

select is(
  (select count(*)::integer from public.worker_payments),
  0, 'a worker cannot read worker_payments at all');

select is(
  (select count(*)::integer from public.worker_payment_allocations),
  0, 'a worker cannot read the allocations either');

select is(
  (select count(*)::integer from public.work_receipts),
  0, 'a worker cannot read work_receipts, which carry everyone''s earnings');

-- The self-service path they *do* have: their own figures, computed by a
-- definer function from their own profile rather than by summing tables they
-- cannot read. v_worker_due itself is security_invoker, so it stays empty for
-- them — that is the office view, not theirs.
select is(
  (public.rpc_my_pay() ->> 'employee_id'),
  'e2000000-0000-0000-0000-000000000001',
  'a worker gets their own figures from rpc_my_pay');

select is(
  (select count(*)::integer from public.v_worker_due),
  0, 'v_worker_due stays empty for a worker — the office view is not theirs');

select * from finish();
rollback;
