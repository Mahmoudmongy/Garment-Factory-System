-- 0112 — تعديل سعر المرحلة لكل صنايعي وقت التسليم (استثناء على التعيين)
--
-- اللي الاختبار بيحرسه:
--   1. p_rate وقت التعيين بيتخزن كسعر التعيين، وrate_override = true لما
--      يختلف عن سعر خطة الأمر.
--   2. الاستلام بيحسب الأجر بسعر الاستثناء ده، حتى لو للصنايعي شرط أجر
--      قطعة مختلف (الاستثناء الصريح بيغلب).
--   3. من غير استثناء، شرط أجر القطعة (employee_pay_terms) بيفضل يحكم زي
--      0049، وإلا سعر خطة الأمر.
--   4. الصنايعي الشهري ما بيكسبش قطعة حتى لو السعر اتعدّل — قبضه من الرواتب.
--   5. السعر السالب بيترفض.
--   6. p_rate المساوي لسعر الخطة مش استثناء (rate_override = false).

begin;
select plan(10);

-- ---------------------------------------------------------------- fixtures
insert into public.customers (id, code, name)
values ('e4400000-0000-0000-0000-0000000001c1', 'T044_C1', 'عميل سعر');

insert into public.employees (id, code, full_name, job_title, status, start_date)
values
  ('e4400000-0000-0000-0000-000000000101', 'T044_W1', 'صنايعي بلا شرط', 'خياط', 'active', current_date - 30),
  ('e4400000-0000-0000-0000-000000000102', 'T044_W2', 'صنايعي بشرط قطعة', 'خياط', 'active', current_date - 30),
  ('e4400000-0000-0000-0000-000000000103', 'T044_W3', 'صنايعي شهري', 'خياط', 'active', current_date - 30);

insert into public.employee_pay_terms (employee_id, pay_basis, piece_rate, effective_from)
values ('e4400000-0000-0000-0000-000000000102', 'piece', 7, current_date);

insert into public.employee_pay_terms (employee_id, pay_basis, monthly_salary, effective_from)
values ('e4400000-0000-0000-0000-000000000103', 'monthly', 5000, current_date);

insert into public.production_orders (id, code, customer_id, model, quantity, order_date, status)
values
  ('e4400000-0000-0000-0000-000000000191', 'T044_O1', 'e4400000-0000-0000-0000-0000000001c1', 'استثناء سعر', 100, current_date, 'open'),
  ('e4400000-0000-0000-0000-000000000192', 'T044_O2', 'e4400000-0000-0000-0000-0000000001c1', 'سعر خطة', 100, current_date, 'open'),
  ('e4400000-0000-0000-0000-000000000193', 'T044_O3', 'e4400000-0000-0000-0000-0000000001c1', 'استثناء يغلب الشرط', 100, current_date, 'open'),
  ('e4400000-0000-0000-0000-000000000194', 'T044_O4', 'e4400000-0000-0000-0000-0000000001c1', 'شرط قطعة', 100, current_date, 'open'),
  ('e4400000-0000-0000-0000-000000000195', 'T044_O5', 'e4400000-0000-0000-0000-0000000001c1', 'شهري', 100, current_date, 'open'),
  ('e4400000-0000-0000-0000-000000000196', 'T044_O6', 'e4400000-0000-0000-0000-0000000001c1', 'نفس سعر الخطة', 100, current_date, 'open');

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values
  ('e4400000-0000-0000-0000-000000000191', 'sew', 'خياطة', 1, 3),
  ('e4400000-0000-0000-0000-000000000192', 'sew', 'خياطة', 1, 4),
  ('e4400000-0000-0000-0000-000000000193', 'sew', 'خياطة', 1, 3),
  ('e4400000-0000-0000-0000-000000000194', 'sew', 'خياطة', 1, 3),
  ('e4400000-0000-0000-0000-000000000195', 'sew', 'خياطة', 1, 3),
  ('e4400000-0000-0000-0000-000000000196', 'sew', 'خياطة', 1, 3);

insert into public.bundles (id, order_id, op_code, size, quantity, status)
values
  ('e4400000-0000-0000-0000-0000000001b1', 'e4400000-0000-0000-0000-000000000191', 'T044_B1', 'm', 100, 'open'),
  ('e4400000-0000-0000-0000-0000000001b2', 'e4400000-0000-0000-0000-000000000192', 'T044_B2', 'm', 100, 'open'),
  ('e4400000-0000-0000-0000-0000000001b3', 'e4400000-0000-0000-0000-000000000193', 'T044_B3', 'm', 100, 'open'),
  ('e4400000-0000-0000-0000-0000000001b4', 'e4400000-0000-0000-0000-000000000194', 'T044_B4', 'm', 100, 'open'),
  ('e4400000-0000-0000-0000-0000000001b5', 'e4400000-0000-0000-0000-000000000195', 'T044_B5', 'm', 100, 'open'),
  ('e4400000-0000-0000-0000-0000000001b6', 'e4400000-0000-0000-0000-000000000196', 'T044_B6', 'm', 100, 'open');

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

-- ---------------------------------------------------------------- A. استثناء يغلب سعر الخطة
select public.rpc_assign_bundle('T044_B1', 'sew',
  'e4400000-0000-0000-0000-000000000101', null, 5);

select is(
  (select rate from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b1' and stage_code = 'sew'),
  5::numeric(14,2),
  'سعر التعيين == السعر المكتوب وقت التسليم (5)'
);

select is(
  (select rate_override from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b1' and stage_code = 'sew'),
  true,
  'السعر المختلف عن الخطة بيتعلّم rate_override = true'
);

select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b1' and stage_code = 'sew'),
  100, 0, 0, current_date, '[]'::jsonb, 't044-r1');

select is(
  (select amount from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.bundle_id = 'e4400000-0000-0000-0000-0000000001b1' and wa.stage_code = 'sew'),
  500::numeric(14,2),
  'الاستلام حسب الاستثناء: 100 × 5 = 500'
);

-- ---------------------------------------------------------------- B. من غير استثناء → سعر الخطة
select public.rpc_assign_bundle('T044_B2', 'sew',
  'e4400000-0000-0000-0000-000000000101');

select is(
  (select rate_override from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b2' and stage_code = 'sew'),
  false,
  'التعيين من غير p_rate مش استثناء'
);

select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b2' and stage_code = 'sew'),
  100, 0, 0, current_date, '[]'::jsonb, 't044-r2');

select is(
  (select amount from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.bundle_id = 'e4400000-0000-0000-0000-0000000001b2' and wa.stage_code = 'sew'),
  400::numeric(14,2),
  'من غير استثناء: 100 × سعر الخطة 4 = 400'
);

-- ---------------------------------------------------------------- C. استثناء يغلب شرط أجر القطعة
select public.rpc_assign_bundle('T044_B3', 'sew',
  'e4400000-0000-0000-0000-000000000102', null, 5);

select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b3' and stage_code = 'sew'),
  100, 0, 0, current_date, '[]'::jsonb, 't044-r3');

select is(
  (select amount from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.bundle_id = 'e4400000-0000-0000-0000-0000000001b3' and wa.stage_code = 'sew'),
  500::numeric(14,2),
  'الاستثناء (5) بيغلب شرط القطعة (7): 500 مش 700'
);

-- ---------------------------------------------------------------- D. من غير استثناء → شرط القطعة
select public.rpc_assign_bundle('T044_B4', 'sew',
  'e4400000-0000-0000-0000-000000000102');

select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b4' and stage_code = 'sew'),
  100, 0, 0, current_date, '[]'::jsonb, 't044-r4');

select is(
  (select amount from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.bundle_id = 'e4400000-0000-0000-0000-0000000001b4' and wa.stage_code = 'sew'),
  700::numeric(14,2),
  'من غير استثناء شرط القطعة (7) بيحكم: 700'
);

-- ---------------------------------------------------------------- E. الشهري ما بيكسبش قطعة
select public.rpc_assign_bundle('T044_B5', 'sew',
  'e4400000-0000-0000-0000-000000000103', null, 9);

select public.rpc_receive_work(
  (select id from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b5' and stage_code = 'sew'),
  100, 0, 0, current_date, '[]'::jsonb, 't044-r5');

select is(
  (select amount from public.work_receipts wr
     join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.bundle_id = 'e4400000-0000-0000-0000-0000000001b5' and wa.stage_code = 'sew'),
  0::numeric(14,2),
  'الصنايعي الشهري إيصاله صفر حتى مع سعر مكتوب — قبضه من الرواتب'
);

-- ---------------------------------------------------------------- F. السعر السالب مرفوض
select throws_ok(
  $$ select public.rpc_assign_bundle('T044_B6', 'sew',
        'e4400000-0000-0000-0000-000000000101', null, -1) $$,
  'P0001', null,
  'سعر سالب بيترفض E_INVALID'
);

-- ---------------------------------------------------------------- G. نفس سعر الخطة مش استثناء
select public.rpc_assign_bundle('T044_B6', 'sew',
  'e4400000-0000-0000-0000-000000000101', null, 3);

select is(
  (select rate_override from public.work_assignments
    where bundle_id = 'e4400000-0000-0000-0000-0000000001b6' and stage_code = 'sew'),
  false,
  'p_rate المساوي لسعر الخطة (3) مش استثناء'
);

select * from finish();
rollback;
