-- ============================================================================
-- 0113 — إصلاح تشغيل الرواتب مع الدفعات اليدوية/السلف + بوابة الصنايعي.
--
-- المشكلات (تقرير المراجعة المحاسبية 2026-12-25):
--
-- R1) `rpc_post_monthly_salaries` كان يطلب من الدالة `fn_period_due` مبلغ
--     الفترة، ثم يمرّره إلى `rpc_pay_worker` الذي يرفض ما يزيد عن
--     `fn_worker_due` (المستحق الكلي). الدفعة الشهرية اليدوية تُسجَّل بلا
--     period_from/period_to، فلا تراها `fn_period_due` كمدفوعة، فيطلب
--     التشغيل شهرًا كاملًا بينما المستحق الكلي صفر → E_OVERPAY، وتفشل
--     المعاملة كلها (كل الموظفين).
--
-- R2) نفس الأثر مع صنايعي القطعة الذي أخذ سلفة غير مخصصة: `fn_period_due`
--     يخصم التخصيصات فقط، بينما `fn_worker_due` يخصم كل المدفوعات.
--
-- R3) `rpc_my_pay_summary` كان يجمع إيصالات القطعة فقط، فالصنايعي الشهري/
--     الأسبوعي/اليومي يرى «المتبقي 0» رغم أن له مستحقًا.
--
-- الإصلاح:
--   * التشغيل يدفع `least(مستحق الفترة، المستحق الكلي)`. لا يطلب أبدًا أكثر
--     مما هو مستحق فعلًا، ولا يعيد دفع ما سبق صرفه.
--   * سطور تخصيص القطعة تُبنى على المبلغ المدفوع فعلًا (لا على مستحق الفترة)
--     حتى تطابق قيد `rpc_pay_worker`.
--   * كل موظف داخل معاملة فرعية (savepoint): فشل موظف واحد يُسجَّل في
--     `failures` ولا يُسقط التشغيل كله، ويُرجَع عدد الناجح/المتخطى/الفاشل.
--   * `rpc_my_pay_summary.remaining_due` أصبح من `fn_worker_due` (يحترم أساس
--     الأجر وتاريخ الشروط)، مع الإبقاء على `earned_accepted` (أجر القطعة)
--     كما هو للتوافق مع الشاشة.
-- ============================================================================
begin;

create or replace function public.rpc_post_monthly_salaries(
  p_month   date,
  p_account uuid default null,
  p_key     text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_from      date := date_trunc('month', p_month)::date;
  v_to        date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_account   uuid := p_account;
  v_emp       record;
  v_due       record;
  v_rec       record;
  v_pay       jsonb;
  v_lines     jsonb;
  v_count     integer := 0;
  v_total     numeric := 0;
  v_skipped   integer := 0;
  v_failed    integer := 0;
  v_failures  jsonb := '[]'::jsonb;
  v_skips     jsonb := '[]'::jsonb;
  v_pay_amount numeric;
  v_left_lines numeric;
  v_take      numeric;
begin
  perform public.fn_require('worker.payment.create');

  if p_month is null then
    perform public.fn_raise('E_REQUIRED', 'pick a month');
  end if;
  if v_to > current_date then
    perform public.fn_raise('E_INVALID', 'this month has not finished yet');
  end if;

  if v_account is null then
    select id into v_account from public.financial_accounts
     where is_active and account_type = 'cash' order by created_at limit 1;
  end if;
  if v_account is null then
    perform public.fn_raise('E_NOT_FOUND', 'there is no cash account to pay from');
  end if;

  for v_emp in
    select id, full_name from public.employees
     where status = 'active'
     order by id
     for update
  loop
    select * into v_due from public.fn_period_due(v_emp.id, v_from, v_to);

    if v_due.due <= 0 then
      v_skipped := v_skipped + 1;
      v_skips := v_skips || jsonb_build_object(
        'employee', v_emp.full_name, 'reason', 'nothing due in this period');
      continue;
    end if;

    /* لا تدفع أكثر من المستحق الكلي: الدفعة اليدوية أو السلفة قد تكون غطّت
       جزءًا من الفترة دون أن تحمل period_from/period_to أو تخصيصًا. */
    v_pay_amount := public.fn_money(least(v_due.due, public.fn_worker_due(v_emp.id)));
    if v_pay_amount <= 0 then
      v_skipped := v_skipped + 1;
      v_skips := v_skips || jsonb_build_object(
        'employee', v_emp.full_name, 'reason', 'already covered by earlier payouts');
      continue;
    end if;

    /* للقطعة: وزّع المبلغ المدفوع على الإيصالات المفتوحة بالترتيب الزمني.
       لا تبنِ السطور على مستحق الفترة الكامل، لأن الدفعة قد تكون أقل منه. */
    v_lines := '[]'::jsonb;
    if v_due.pay_basis = 'piece' then
      v_left_lines := v_pay_amount;
      for v_rec in
        select wr.id,
               public.fn_money(wr.amount - public.fn_receipt_paid(wr.id)) as open_amount
          from public.work_receipts wr
          join public.work_assignments wa on wa.id = wr.assignment_id
         where wa.employee_id = v_emp.id
           and wr.receipt_date between v_from and v_to
           and wr.amount - public.fn_receipt_paid(wr.id) > 0
         order by wr.receipt_date, wr.id
         for update of wr
      loop
        exit when v_left_lines <= 0;
        v_take := public.fn_money(least(v_rec.open_amount, v_left_lines));
        if v_take > 0 then
          v_lines := v_lines || jsonb_build_object('receipt_id', v_rec.id, 'amount', v_take);
          v_left_lines := public.fn_money(v_left_lines - v_take);
        end if;
      end loop;
    end if;

    /* معاملة فرعية لكل موظف: فشل واحد لا يُسقط التشغيل كله. */
    begin
      v_pay := public.rpc_pay_worker(
        v_emp.id, v_pay_amount, v_account, v_to, v_lines,
        'راتب ' || to_char(v_from, 'YYYY-MM'), null);

      update public.worker_payments
         set period_from = v_from, period_to = v_to
       where id = (v_pay ->> 'id')::uuid;

      v_count := v_count + 1;
      v_total := public.fn_money(v_total + v_pay_amount);
    exception when others then
      v_failed := v_failed + 1;
      v_failures := v_failures || jsonb_build_object(
        'employee', v_emp.full_name, 'error', sqlerrm);
    end;
  end loop;

  perform public.fn_audit('post_salaries', 'worker_payments', to_char(v_from, 'YYYY-MM'), null,
                          jsonb_build_object('employees', v_count, 'total', v_total,
                                             'skipped', v_skipped, 'failed', v_failed));
  return jsonb_build_object(
    'month', to_char(v_from, 'YYYY-MM'),
    'employees', v_count,
    'skipped', v_skipped,
    'failed', v_failed,
    'failures', v_failures,
    'skips', v_skips,
    'total', public.fn_money(v_total)
  );
end;
$$;

create or replace function public.rpc_my_pay_summary()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_emp    uuid;
  v_piece  numeric := 0;
  v_paid   numeric := 0;
  v_due    numeric := 0;
begin
  select p.employee_id
    into v_emp
    from public.profiles p
   where p.id = auth.uid()
     and p.is_active;

  if v_emp is null then
    perform public.fn_raise('E_NO_EMPLOYEE_LINKED',
      'your login is not linked to an employee card');
  end if;

  select coalesce(sum(wr.amount), 0)
    into v_piece
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = v_emp;

  select coalesce(sum(wp.amount), 0)
    into v_paid
    from public.worker_payments wp
   where wp.employee_id = v_emp
     and wp.status = 'active';

  /* المستحق يحترم أساس الأجر: قطعة أو شهري/أسبوعي/يومي. السابق كان يجمع
     إيصالات القطعة فقط، فيظهر صفرًا للصنايعي بالراتب. */
  v_due := public.fn_worker_due(v_emp);

  return jsonb_build_object(
    'earned_accepted', public.fn_money(v_piece),
    'paid_total', public.fn_money(v_paid),
    'remaining_due', public.fn_money(v_due)
  );
end;
$$;

revoke all on function public.rpc_post_monthly_salaries(date, uuid, text) from public, anon;
grant execute on function public.rpc_post_monthly_salaries(date, uuid, text)
  to authenticated, service_role;

revoke all on function public.rpc_my_pay_summary() from public, anon;
grant execute on function public.rpc_my_pay_summary() to authenticated, service_role;

commit;
