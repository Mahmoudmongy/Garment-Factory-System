-- شاشة صرف الأجور: الرقم اللي الشاشة بتعرضه لازم يساوي المستحق في كل الحالات.
--
-- القاعدة اللي الاختبار بيحميها: مجموع الإيصالات المفتوحة للصنايعي = المستحق
-- عليه. لو اختلفوا، الشاشة هتعرض صرف على فلوس اتدفعت، أو هتمنع صرف على فلوس
-- لسه مستحقة. الحالتان ماليتين.
--
-- العيب اللي الاختبار ده اتكتب عشانه: زرار الصرف كان بينادي rpc_post_cash
-- (alias لـrpc_post_manual_transaction)، اللي بيطلّع الفلوس من الخزنة من غير
-- ما يسجلها في worker_payments. فالمستحق كان بيفضل زي ما هو بعد الصرف.
begin;
select plan(10);

-- ---------------------------------------------------------------- fixtures
insert into public.employees (id, code, full_name, craft_stages, status)
values ('e7500000-0000-0000-0000-000000000001', 'TSTW_PAY', 'صنايعي شاشة الصرف', '{collar}', 'active')
on conflict (code) do nothing;

insert into auth.users (id, email)
values ('75757575-7575-7575-7575-757575757575', 'tst_wpay@local')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name)
values ('75757575-7575-7575-7575-757575757575', 'tst_wpay', 'محاسب')
on conflict (id) do nothing;
delete from public.user_roles where profile_id = '75757575-7575-7575-7575-757575757575';
insert into public.user_roles (profile_id, role_id)
select '75757575-7575-7575-7575-757575757575', r.id
  from public.roles r where r.code = 'super_admin'
on conflict do nothing;

select set_config('request.jwt.claims',
  '{"sub":"75757575-7575-7575-7575-757575757575","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '75757575-7575-7575-7575-757575757575', true);

-- حساب خزنة للصرف منه. الاختبار بيعتمد على حساب موجود في seed_base،
-- مش بيخترع واحد — الحسابات بتيجي من الإعداد ومحاولة إنشاء واحد هنا
-- هتخلي الاختبار يعتمد على دالة مش جزء من العقد.
select isnt(
  (select count(*) from public.financial_accounts where is_active), 0::bigint,
  'في خزنة معرّفة نقدر نصرف منها');

-- عميل وأمر إنتاج وإيصالان للصنايعي: 300 و 200 = 500 مستحق.
do $$
declare
  v_emp  uuid := 'e7500000-0000-0000-0000-000000000001';
  v_cust uuid;
  v_ord  uuid;
  v_b1   uuid;
  v_b2   uuid;
  v_wa1  uuid;
  v_wa2  uuid;
begin
  insert into public.customers (code, name)
  values ('TSTW_CUST', 'عميل اختبار الصرف') returning id into v_cust;

  insert into public.production_orders (code, customer_id, model, quantity, order_date, status)
  values ('TSTW_ORD', v_cust, 'موديل اختبار', 500, current_date, 'open')
  returning id into v_ord;

  insert into public.bundles (order_id, op_code, size, quantity, status)
  values (v_ord, 'TSTW_B1', 'm', 300, 'in_progress') returning id into v_b1;
  insert into public.bundles (order_id, op_code, size, quantity, status)
  values (v_ord, 'TSTW_B2', 'l', 200, 'in_progress') returning id into v_b2;

  insert into public.work_assignments (bundle_id, stage_code, employee_id, quantity, rate, status)
  values (v_b1, 'collar', v_emp, 300, 1, 'received') returning id into v_wa1;
  insert into public.work_assignments (bundle_id, stage_code, employee_id, quantity, rate, status)
  values (v_b2, 'collar', v_emp, 200, 1, 'received') returning id into v_wa2;

  insert into public.work_receipts (assignment_id, accepted, rejected, rework, amount, receipt_date)
  values (v_wa1, 300, 0, 0, 300, current_date - 2);
  insert into public.work_receipts (assignment_id, accepted, rejected, rework, amount, receipt_date)
  values (v_wa2, 200, 0, 0, 200, current_date - 1);
end $$;

-- ------------------------------------------------------------ assertions

-- 1) الشاشة بتعرض إيصالين مفتوحين.
select is(
  (select count(*)::int from public.v_ui_worker_receipts
    where employee_id = 'e7500000-0000-0000-0000-000000000001'),
  2, 'الشاشة بتعرض الإيصالين المفتوحين');

-- 2) مجموع المفتوح = المستحق (500).
select is(
  (select public.fn_money(sum(open_amount)) from public.v_ui_worker_receipts
    where employee_id = 'e7500000-0000-0000-0000-000000000001'),
  500.00::numeric, 'مجموع المفتوح = المستحق قبل أي صرف');

-- 3) الدفعة الجزئية على إيصال واحد تقفل الجزء ده بس.
do $$
declare
  v_acc uuid := (select id from public.financial_accounts where is_active limit 1);
  v_r1  uuid := (select id from public.v_ui_worker_receipts
                  where employee_id = 'e7500000-0000-0000-0000-000000000001'
                  order by receipt_date limit 1);
begin
  perform public.rpc_pay_worker(
    'e7500000-0000-0000-0000-000000000001', 100, v_acc, current_date,
    jsonb_build_array(jsonb_build_object('receipt_id', v_r1, 'amount', 100)),
    'دفعة جزئية', 'tst-wpay-1');
end $$;

select is(
  (select public.fn_money(sum(open_amount)) from public.v_ui_worker_receipts
    where employee_id = 'e7500000-0000-0000-0000-000000000001'),
  400.00::numeric, 'بعد صرف 100، المفتوح 400');

-- 4) والمستحق في كارت الصنايعي بيقول نفس الرقم.
select is(
  (select public.fn_money(remaining_due) from public.v_ui_workers
    where id = 'e7500000-0000-0000-0000-000000000001'),
  400.00::numeric, 'المستحق في كارت الصنايعي = المفتوح في شاشة الصرف');

-- 5) سلفة 150 بدون توزيع: المستحق يقل، والإيصالات المفتوحة تقل بنفس المقدار.
do $$
declare
  v_acc uuid := (select id from public.financial_accounts where is_active limit 1);
begin
  perform public.rpc_pay_worker(
    'e7500000-0000-0000-0000-000000000001', 150, v_acc, current_date,
    '[]'::jsonb, 'سلفة', 'tst-wpay-2');
end $$;

select is(
  (select public.fn_money(sum(open_amount)) from public.v_ui_worker_receipts
    where employee_id = 'e7500000-0000-0000-0000-000000000001'),
  250.00::numeric, 'السلفة اتخصمت من المفتوح — 250 مش 400');

-- 6) والمستحق لسه مطابق.
select is(
  (select public.fn_money(remaining_due) from public.v_ui_workers
    where id = 'e7500000-0000-0000-0000-000000000001'),
  250.00::numeric, 'المستحق بعد السلفة 250');

-- 7) السلفة اتخصمت من الأقدم أولًا.
select is(
  (select public.fn_money(advance_applied) from public.v_ui_worker_receipts
    where employee_id = 'e7500000-0000-0000-0000-000000000001'
    order by receipt_date limit 1),
  150.00::numeric, 'السلفة كلها وقعت على الإيصال الأقدم');

-- 8) الصرف الزايد بيترفض — مفيش صرف أكتر من المستحق.
select throws_ok(
  $$ select public.rpc_pay_worker(
       'e7500000-0000-0000-0000-000000000001', 999,
       (select id from public.financial_accounts where is_active limit 1),
       current_date, '[]'::jsonb, 'زايد', 'tst-wpay-3') $$,
  'P0001', null, 'الصرف أكتر من المستحق بيترفض');

-- 9) الـview عليه صلاحية قراءة لـauthenticated — الدرس من 0074.
select is(
  has_table_privilege('authenticated', 'public.v_ui_worker_receipts', 'select'),
  true, 'v_ui_worker_receipts مقروءة بدور authenticated');

select * from finish();
rollback;
