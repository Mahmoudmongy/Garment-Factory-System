-- 027 — تصحيح عدد الشنطة بعد القص، وأجر الصنايعي على المقبول.
--
-- الحالتان اللي الملف ده بيحرسهما:
--
--   1. القص على الأرض ما بيطابقش الورقة. قبل 0071 كان الحل الوحيد إما تقسيم
--      الشنطة (بيزوّد الأكواد) أو إلغاء الأمر وإعادة القص (بيمسح الشغل).
--      التعديل في مكانه لازم يقبل التصحيح ويرفض الحالات اللي بتكسر الحسابات:
--      صفر أو أقل، شنطة عليها شغل، ومجموع يفوق كمية الأمر.
--
--   2. الأجر لازم يتعرض على المقبول. الشاشة القديمة كانت بتضرب السعر في العدد
--      المسلَّم كله، فالرفض ما كانش بيوصل للصنايعي غير يوم القبض.
begin;
select plan(13);

-- ---------------------------------------------------------------- fixtures
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.customers (id, code, name, created_by)
values ('ee000000-0000-0000-0000-000000000001', 'CUS9001', 'عميل اختبار الشنط',
        '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, quantity, unit_price, order_date, status, created_by)
values ('ee000000-0000-0000-0000-000000000002', 'PO9001',
        'ee000000-0000-0000-0000-000000000001', 'موديل اختبار', 100, 10,
        current_date, 'open', '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate, depends_on)
values ('ee000000-0000-0000-0000-000000000002', 'collar', 'الكول', 1, 2.50, '{}')
on conflict (order_id, stage_code) do nothing;

insert into public.bundles (id, order_id, op_code, quantity, size, created_by)
values
  ('ee000000-0000-0000-0000-00000000000a', 'ee000000-0000-0000-0000-000000000002',
   'BND9001', 40, 'M', '11111111-1111-1111-1111-111111111111'),
  ('ee000000-0000-0000-0000-00000000000b', 'ee000000-0000-0000-0000-000000000002',
   'BND9002', 40, 'L', '11111111-1111-1111-1111-111111111111')
on conflict (op_code) do nothing;

-- ------------------------------------------- the count can be corrected
select is(
  (public.rpc_adjust_bundle_quantity(
     'ee000000-0000-0000-0000-00000000000a', 38, 'المتر طلع أقل', 'k-adj-1'
   ) ->> 'changed')::boolean,
  true,
  'a bundle count is corrected after the cut'
);

select is(
  (select quantity from public.bundles where op_code = 'BND9001'),
  38,
  'the new count is what the bundle now holds'
);

-- ------------------------------------------------- refuses nonsense counts
select throws_ok(
  $$select public.rpc_adjust_bundle_quantity(
      'ee000000-0000-0000-0000-00000000000a', 0, null, 'k-adj-2')$$,
  'P0001',
  'عدد القطع لازم يكون أكبر من صفر',
  'a zero count is refused'
);

-- 38 + 40 = 78, so raising the first bundle to 100 would exceed the 100-piece order.
select throws_ok(
  $$select public.rpc_adjust_bundle_quantity(
      'ee000000-0000-0000-0000-00000000000a', 100, null, 'k-adj-3')$$,
  'P0001',
  'مجموع الشنط هيبقى 140 والكمية المتفق عليها 100',
  'a count that overflows the order quantity is refused'
);

-- ------------------------------------------------- work on the bundle locks it
insert into public.employees (id, code, full_name, craft_stages, created_by)
values ('ee000000-0000-0000-0000-0000000000e1', 'EMP9001', 'صنايعي اختبار',
        '{collar}', '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.work_assignments (id, bundle_id, stage_code, employee_id, quantity, rate)
values ('ee000000-0000-0000-0000-0000000000a1', 'ee000000-0000-0000-0000-00000000000b',
        'collar', 'ee000000-0000-0000-0000-0000000000e1', 40, 2.50)
on conflict do nothing;

select throws_ok(
  $$select public.rpc_adjust_bundle_quantity(
      'ee000000-0000-0000-0000-00000000000b', 35, null, 'k-adj-4')$$,
  'P0001',
  'الشنطة عليها شغل مسلَّم أو مستلم — مينفعش عددها يتعدّل',
  'a bundle already handed to a worker cannot be re-counted'
);

-- ------------------------------------- earnings follow accepted pieces only
-- 40 pieces assigned at 2.50, but only 36 accepted and 4 rejected. The worker
-- must see 90.00 — not the 100.00 the old screen showed.
insert into public.work_receipts (assignment_id, accepted, rejected, rework, amount, receipt_date)
values ('ee000000-0000-0000-0000-0000000000a1', 36, 4, 0,
        public.fn_receipt_amount('ee000000-0000-0000-0000-0000000000e1', 'collar', 36, current_date),
        current_date)
on conflict do nothing;

select is(
  (select sum(amount) from public.work_receipts
    where assignment_id = 'ee000000-0000-0000-0000-0000000000a1'),
  90.00::numeric,
  'the receipt is priced on the accepted pieces, not the assigned ones'
);

-- Now read it back the way the worker's own screen does.
insert into auth.users (id, email)
values ('ee000000-0000-0000-0000-0000000000f1', 't_worker@factory.internal')
on conflict (id) do nothing;

insert into public.profiles (id, username, display_name, employee_id, is_active, created_by)
values ('ee000000-0000-0000-0000-0000000000f1', 't_worker', 'صنايعي اختبار',
        'ee000000-0000-0000-0000-0000000000e1', true,
        '11111111-1111-1111-1111-111111111111')
on conflict (id) do nothing;

-- The net figure subtracts active payouts only. A void payout must not reduce it.
insert into public.worker_payments
  (id, code, employee_id, account_id, amount, period_from, period_to, payment_date, notes, created_by)
values
  ('ee000000-0000-0000-0000-0000000000f2', 'PAY9001',
   'ee000000-0000-0000-0000-0000000000e1',
   (select id from public.financial_accounts order by code limit 1),
   20, current_date, current_date, current_date, 'دفعة اختبار سارية',
   '11111111-1111-1111-1111-111111111111'),
  ('ee000000-0000-0000-0000-0000000000f3', 'PAY9002',
   'ee000000-0000-0000-0000-0000000000e1',
   (select id from public.financial_accounts order by code limit 1),
   30, current_date, current_date, current_date, 'دفعة اختبار ملغاة',
   '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

update public.worker_payments set status = 'void'
 where id = 'ee000000-0000-0000-0000-0000000000f3';

set local request.jwt.claims = '{"sub":"ee000000-0000-0000-0000-0000000000f1","role":"authenticated"}';

select is(
  (public.rpc_my_work() ->> 'earned_accepted')::numeric,
  90.00::numeric,
  'the worker sees their accepted earnings, not a projection'
);

select is(
  (public.rpc_my_pay_summary() ->> 'earned_accepted')::numeric,
  90.00::numeric,
  'the private pay summary returns the accepted wage total'
);

select is(
  (public.rpc_my_pay_summary() ->> 'paid_total')::numeric,
  20.00::numeric,
  'the private pay summary subtracts active payouts but ignores void payouts'
);

select is(
  (public.rpc_my_pay_summary() ->> 'remaining_due')::numeric,
  70.00::numeric,
  'the worker sees only the remaining accepted wage after payouts'
);

select is(
  jsonb_array_length(public.rpc_my_work() -> 'submitted'),
  1,
  'the worker sees the job they submitted in its own list'
);

select is(
  (public.rpc_my_work() -> 'submitted' -> 0 ->> 'rejected')::integer,
  4,
  'the rejected pieces are shown next to the accepted ones'
);

select is(
  (public.rpc_my_work() -> 'submitted' -> 0 ->> 'amount')::numeric,
  90.00::numeric,
  'the submitted row carries the money that was actually earned'
);

select * from finish();
rollback;
