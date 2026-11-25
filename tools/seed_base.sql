-- Reference + demo data for local verification. Mirrors the shape of the reference app
-- so the screens have something to show. Safe to re-run: every insert is guarded.
--
-- Written against the v2 schema (supabase/migrations/0001..0019). Two things differ
-- from the v1 seed this replaces:
--   * profiles has no is_superuser column — superuser means holding the `super_admin`
--     role, which migration 0008 already seeds.
--   * stage_templates / stage_template_stages are now workflow_templates /
--     workflow_template_stages.
-- Only what the SQL suites assert on lives here; richer demo data is in
-- tools/seed_demo.sql so it cannot collide with the codes the suites check.

set client_min_messages = warning;
-- Everything below that goes through a permission-checked RPC signs in as the admin,
-- so that profile has to exist first.
set request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- admin login
insert into auth.users (id, email)
values ('11111111-1111-1111-1111-111111111111', 'admin@factory.internal')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name, is_active, created_by)
values ('11111111-1111-1111-1111-111111111111', 'admin', 'المدير', true,
        '11111111-1111-1111-1111-111111111111')
on conflict (id) do update set is_active = true;

-- Superuser comes from the role, not a profile column.
insert into public.user_roles (profile_id, role_id, granted_by)
select '11111111-1111-1111-1111-111111111111', r.id, '11111111-1111-1111-1111-111111111111'
from public.roles r where r.code = 'super_admin'
on conflict (profile_id, role_id) do nothing;

-- a foreman login for permission testing
insert into auth.users (id, email)
values ('22222222-2222-2222-2222-222222222222', 'foreman@factory.internal')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name, is_active, created_by)
values ('22222222-2222-2222-2222-222222222222', 'foreman', 'رئيس العمال', true,
        '11111111-1111-1111-1111-111111111111')
on conflict (id) do update set is_active = true;

insert into public.user_roles (profile_id, role_id, granted_by)
select '22222222-2222-2222-2222-222222222222', r.id, '11111111-1111-1111-1111-111111111111'
from public.roles r where r.code = 'foreman'
on conflict (profile_id, role_id) do nothing;

-- ---------------------------------------------------------------- stage templates
-- Migration 0008 already seeds the default `shirt` template with 8 stages. 001_core
-- builds its own template because it asserts a 7-stage snapshot; this one exists so
-- the template screen and the order form have a second, non-default choice.
insert into public.workflow_templates (id, code, name_ar, is_default, is_active)
values ('aaaaaaaa-0000-0000-0000-000000000001', 'seed_jacket', 'جاكت', false, true)
on conflict (code) do nothing;

insert into public.workflow_template_stages
  (template_id, seq, stage_code, name_ar, rate, depends_on)
values
  ('aaaaaaaa-0000-0000-0000-000000000001', 1, 'collar',   'الكول',   2.50, '{}'),
  ('aaaaaaaa-0000-0000-0000-000000000001', 2, 'chest',    'الأمام',  2.00, '{}'),
  ('aaaaaaaa-0000-0000-0000-000000000001', 3, 'back',     'الظهر',   2.00, '{}'),
  ('aaaaaaaa-0000-0000-0000-000000000001', 4, 'assembly', 'التجميع', 3.00, '{collar,chest,back}'),
  ('aaaaaaaa-0000-0000-0000-000000000001', 5, 'finish',   'التشطيب', 2.00, '{assembly}'),
  ('aaaaaaaa-0000-0000-0000-000000000001', 6, 'ironing',  'الكي',    1.50, '{finish}'),
  ('aaaaaaaa-0000-0000-0000-000000000001', 7, 'quality',  'الجودة',  1.00, '{ironing}')
on conflict (template_id, stage_code) do nothing;

-- ---------------------------------------------------------------- accounts, warehouses, items
-- 001_core asserts balances against the account codes CASH1 / BANK1.
insert into public.financial_accounts
  (id, code, name, account_type, opening_balance, created_by)
values
  ('bbbbbbbb-0000-0000-0000-000000000001', 'CASH1', 'الخزنة الرئيسية', 'cash', 50000,
   '11111111-1111-1111-1111-111111111111'),
  ('bbbbbbbb-0000-0000-0000-000000000002', 'BANK1', 'البنك الأهلي', 'bank', 100000,
   '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.items (id, code, name, category, base_unit, created_by)
values
  ('cccccccc-0000-0000-0000-000000000001', 'ITM0001', 'قماش قطن', 'fabric', 'متر',
   '11111111-1111-1111-1111-111111111111'),
  ('cccccccc-0000-0000-0000-000000000002', 'ITM0002', 'خيط أبيض', 'thread', 'بكرة',
   '11111111-1111-1111-1111-111111111111'),
  ('cccccccc-0000-0000-0000-000000000003', 'ITM0003', 'سوستة', 'zipper', 'قطعة',
   '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

-- Migration 0008 already seeds the three fixed warehouses (WH-CF / WH-FC / WH-FG).
insert into public.warehouses (id, code, name, kind, created_by)
values
  ('dddddddd-0000-0000-0000-000000000001', 'WH01', 'مخزن قماش العملاء', 'customer_fabric',
   '11111111-1111-1111-1111-111111111111'),
  ('dddddddd-0000-0000-0000-000000000002', 'WH02', 'مخزن المستلزمات', 'factory_consumables',
   '11111111-1111-1111-1111-111111111111'),
  ('dddddddd-0000-0000-0000-000000000003', 'WH03', 'مخزن التام', 'finished_goods',
   '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

-- ---------------------------------------------------------------- codes counter warm-up
-- The counters must start past the codes seeded above, or the first document the
-- user creates collides with a demo row (ITM0004 vs a fresh ITM0001).
insert into public.code_counters (prefix, last_value) values
  ('CUS', 0), ('W', 0), ('EMP', 0), ('PO', 0), ('BND', 0), ('DLV', 0), ('RET', 0),
  ('ITM', 3), ('WH', 3), ('MCH', 0), ('ACC', 0)
on conflict (prefix) do update
  set last_value = greatest(public.code_counters.last_value, excluded.last_value);
