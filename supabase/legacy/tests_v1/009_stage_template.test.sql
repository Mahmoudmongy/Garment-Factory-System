-- The stage template contract: what the editor checks, the database checks too.
--
-- Every assertion here corresponds to a template that would otherwise save and
-- then block the floor — stages that can never become ready, or an order whose
-- finished state is ambiguous. The last block proves the happy path still works,
-- because a validator that refuses everything passes a suite of refusals.
begin;
select plan(16);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- refusals
select throws_ok(
  $$select public.rpc_save_stage_template(null, '', '[{"seq":1,"name_ar":"قص","code":"cut"}]'::jsonb)$$,
  'P0001', 'E_NAME_REQUIRED',
  'a template without a name is refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب فاضي', '[]'::jsonb)$$,
  'P0001', 'E_STAGES_REQUIRED',
  'a template with no stages is refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب',
      '[{"seq":1,"name_ar":"قص","code":""}]'::jsonb)$$,
  'P0001', 'E_STAGE_CODE_REQUIRED',
  'a stage without a code is refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب',
      '[{"seq":1,"name_ar":"","code":"cut"}]'::jsonb)$$,
  'P0001', 'E_STAGE_NAME_REQUIRED — cut',
  'a stage without a name is refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب',
      '[{"seq":1,"name_ar":"قص","code":"cut"},
        {"seq":2,"name_ar":"خياطة","code":"cut"}]'::jsonb)$$,
  'P0001', 'E_STAGE_CODE_DUP — cut',
  'two stages sharing a code are refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب',
      '[{"seq":1,"name_ar":"قص","code":"cut","depends_on":["ghost"]}]'::jsonb)$$,
  'P0001', 'E_STAGE_DEP_UNKNOWN — ghost',
  'a dependency on a code outside the template is refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب',
      '[{"seq":1,"name_ar":"قص","code":"cut","depends_on":["sew"]},
        {"seq":2,"name_ar":"خياطة","code":"sew","depends_on":["cut"]}]'::jsonb)$$,
  'P0001', 'E_STAGE_DEP_CYCLE — %',
  'a two-stage cycle is refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب',
      '[{"seq":1,"name_ar":"قص","code":"cut","depends_on":["cut"]}]'::jsonb)$$,
  'P0001', 'E_STAGE_DEP_CYCLE — cut',
  'a stage depending on itself is refused');

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'قالب',
      '[{"seq":1,"name_ar":"قص","code":"a","is_final":true},
        {"seq":2,"name_ar":"خياطة","code":"b","is_final":true}]'::jsonb)$$,
  'P0001', 'E_STAGE_MULTI_FINAL',
  'two final stages are refused');

-- ---------------------------------------------------------------- the happy path
-- A diamond: both branches depend on cutting, and finishing depends on both.
-- This is the shape the contract has to allow, not just reject around.
select lives_ok(
  $$select public.rpc_save_stage_template(null, 'قالب اختبار',
      '[{"seq":1,"name_ar":"قص","code":"cut"},
        {"seq":2,"name_ar":"خياطة","code":"sew","depends_on":["cut"]},
        {"seq":3,"name_ar":"أوفر","code":"over","depends_on":["cut"]},
        {"seq":4,"name_ar":"تشطيب","code":"fin","depends_on":["sew","over"],"is_final":true}]'::jsonb)$$,
  'a valid diamond template saves');

select is(
  (select count(*)::int from public.stage_template_stages
    where template_id = (select id from public.stage_templates where name_ar = 'قالب اختبار')),
  4, 'all four stages were stored');

select is(
  (select depends_on from public.stage_template_stages
    where template_id = (select id from public.stage_templates where name_ar = 'قالب اختبار')
      and code = 'fin'),
  array['sew','over'], 'the finishing stage kept both dependencies');

select is(
  (select seq from public.stage_template_stages
    where template_id = (select id from public.stage_templates where name_ar = 'قالب اختبار')
      and code = 'fin'),
  4, 'sequence numbers are stored as sent');

-- Saving over an existing template replaces its stages rather than appending.
select lives_ok(
  format($$select public.rpc_save_stage_template(%L, 'قالب اختبار',
      '[{"seq":1,"name_ar":"قص","code":"cut","is_final":true}]'::jsonb)$$,
    (select id from public.stage_templates where name_ar = 'قالب اختبار')),
  'an existing template can be saved again');

select is(
  (select count(*)::int from public.stage_template_stages
    where template_id = (select id from public.stage_templates where name_ar = 'قالب اختبار')),
  1, 'the resave replaced the stages instead of appending');

-- ---------------------------------------------------------------- permission
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';

select throws_ok(
  $$select public.rpc_save_stage_template(null, 'منتحل',
      '[{"seq":1,"name_ar":"قص","code":"cut"}]'::jsonb)$$,
  'P0001', 'E_PERM — production.order.edit',
  'a foreman cannot edit templates');

select * from finish();
rollback;
