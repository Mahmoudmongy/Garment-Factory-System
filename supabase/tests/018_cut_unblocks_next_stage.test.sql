-- Cutting must unblock the stage after it.
--
-- The bug this file protects against: rpc_execute_cutting created bundles and
-- nothing else. The 'cut' stage never got a work_receipt, and
-- v_ui_bundle_queue decides readiness from receipts, so every stage with
-- depends_on = {cut} stayed closed forever. In production that read as "the
-- work disappears after cutting" — the bundles existed, the sewer's queue was
-- empty, and nothing said why.
--
-- Two ways a cut can happen, and both must leave the line moving:
--   1. the cutter has an employee card → the cut is recorded as a receipt in
--      their name, so their piece wage exists and the next stage opens;
--   2. the cutter has no card (an owner cutting their own order) → the bundles
--      still get made, and the cut waits in the queue for a real cutter.
--      It must never be skipped silently.
begin;
select plan(8);

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values ('c0000000-0000-0000-0000-00000000c001', 'TSTC_C', 'عميل قص')
on conflict (code) do nothing;

insert into public.employees (id, code, full_name, craft_stages)
values ('e0000000-0000-0000-0000-00000000c001', 'TSTC_CUT', 'قصاص', '{cut}'),
       ('e0000000-0000-0000-0000-00000000c002', 'TSTC_SEW', 'خياط', '{sew}')
on conflict (code) do nothing;

-- Two logins: one linked to the cutter's card, one with no card at all.
-- profiles.id references auth.users, so the auth row has to exist first.
insert into auth.users (id, email)
values ('c1000000-0000-0000-0000-00000000c001', 'tstc_cutter@factory.internal'),
       ('c1000000-0000-0000-0000-00000000c002', 'tstc_owner@factory.internal')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name, employee_id, is_active, created_by)
values ('c1000000-0000-0000-0000-00000000c001', 'tstc_cutter', 'قصاص',
        'e0000000-0000-0000-0000-00000000c001', true,
        '11111111-1111-1111-1111-111111111111'),
       ('c1000000-0000-0000-0000-00000000c002', 'tstc_owner', 'صاحب', null, true,
        '11111111-1111-1111-1111-111111111111')
on conflict (id) do update set employee_id = excluded.employee_id;

insert into public.user_roles (profile_id, role_id)
select v.pid, r.id from (values
  ('c1000000-0000-0000-0000-00000000c001'::uuid),
  ('c1000000-0000-0000-0000-00000000c002'::uuid)) v(pid)
join public.roles r on r.code in ('worker', 'super_admin')
on conflict do nothing;

-- Both logins need to run cutting and claim work.
insert into public.role_permissions (role_id, permission_key)
select r.id, p.key from public.roles r
join (values ('production.cutting.execute'), ('production.self_assign'),
             ('production.self_submit'), ('production.receive')) p(key) on true
where r.code in ('worker', 'super_admin')
on conflict do nothing;

create or replace function pg_temp.mk_order(p_code text) returns uuid
language plpgsql as $$
declare v_id uuid;
begin
  insert into public.production_orders
    (code, customer_id, model, unit_price, quantity, order_date, status)
  values (p_code, 'c0000000-0000-0000-0000-00000000c001', 'قميص', 100, 50,
          current_date, 'open')
  returning id into v_id;

  insert into public.production_order_stages
    (order_id, seq, stage_code, name_ar, rate, depends_on)
  values (v_id, 1, 'cut', 'القص', 5, '{}'),
         (v_id, 2, 'sew', 'الخياطة', 10, '{cut}');
  return v_id;
end $$;

-- ------------------------------------- case 1: cutter with an employee card
-- The orders are built before switching role: the fixtures write tables
-- directly, and an `authenticated` session is not allowed to.
select pg_temp.mk_order('TSTC1');
select pg_temp.mk_order('TSTC2');

set local request.jwt.claims = '{"sub":"c1000000-0000-0000-0000-00000000c001","role":"authenticated"}';
set local role authenticated;

select public.rpc_execute_cutting(
  (select id from public.production_orders where code = 'TSTC1'),
  '[{"quantity":50,"size":"L"}]'::jsonb);

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000000","role":"authenticated"}';

select is(
  (select count(*)::integer from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
     join public.production_orders o on o.id = (
       select b.order_id from public.bundles b where b.id = wa.bundle_id)
    where o.code = 'TSTC1' and wa.stage_code = 'cut'
      and wa.employee_id = 'e0000000-0000-0000-0000-00000000c001'),
  1, 'a cutter with a card gets a cut receipt in their own name');

select is(
  (select wr.amount from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
     join public.bundles b on b.id = wa.bundle_id
     join public.production_orders o on o.id = b.order_id
    where o.code = 'TSTC1' and wa.stage_code = 'cut'),
  250.00, 'the cut wage is quantity × that order''s cut rate');

-- The point of the whole fix: the next stage is now open, not blocked.
select is(
  (select count(*)::integer from public.v_ui_bundle_queue q
     join public.production_orders o on o.id = q.order_id
    where o.code = 'TSTC1' and q.stage_code = 'sew' and q.deps_done),
  1, 'the sew stage is ready as soon as the cut is recorded');

-- --------------------------------- case 2: owner cutting without a card
set local request.jwt.claims = '{"sub":"c1000000-0000-0000-0000-00000000c002","role":"authenticated"}';
set local role authenticated;

select public.rpc_execute_cutting(
  (select id from public.production_orders where code = 'TSTC2'),
  '[{"quantity":50,"size":"L"}]'::jsonb);

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000000","role":"authenticated"}';

select is(
  (select count(*)::integer from public.bundles b
     join public.production_orders o on o.id = b.order_id
    where o.code = 'TSTC2'),
  1, 'the bundles are created even when the cutter has no employee card');

select is(
  (select count(*)::integer from public.work_assignments wa
     join public.bundles b on b.id = wa.bundle_id
     join public.production_orders o on o.id = b.order_id
    where o.code = 'TSTC2' and wa.stage_code = 'cut'),
  0, 'no cut receipt is invented for a login with no employee card');

select is(
  (select count(*)::integer from public.v_ui_bundle_queue q
     join public.production_orders o on o.id = q.order_id
    where o.code = 'TSTC2' and q.stage_code = 'cut'
      and q.deps_done and not q.stage_done),
  1, 'an unrecorded cut shows as available work, not as a finished stage');

select is(
  (select count(*)::integer from public.v_ui_bundle_queue q
     join public.production_orders o on o.id = q.order_id
    where o.code = 'TSTC2' and q.stage_code = 'sew' and q.deps_done),
  0, 'sew stays closed while the cut has not been received');

-- A cut must never be skipped: the cutter claims it and the gate opens.
set local request.jwt.claims = '{"sub":"c1000000-0000-0000-0000-00000000c001","role":"authenticated"}';
set local role authenticated;

select public.rpc_claim_work(
  (select q.bundle_id from public.v_ui_bundle_queue q
     join public.production_orders o on o.id = q.order_id
    where o.code = 'TSTC2' and q.stage_code = 'cut'), 'cut');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000000","role":"authenticated"}';

select is(
  (select count(*)::integer from public.v_ui_bundle_queue q
     join public.production_orders o on o.id = q.order_id
    where o.code = 'TSTC2' and q.stage_code = 'cut' and q.open_assignment),
  1, 'claiming the cut puts it in the cutter''s hands');

select * from finish();
rollback;
