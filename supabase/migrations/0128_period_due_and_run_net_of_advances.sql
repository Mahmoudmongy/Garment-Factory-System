/* ============================================================================
   0128 — السلفة تُخصم من مستحق الفترة، وسطور تشغيل الرواتب تُبنى على الصافي.

   السلفة دفعة بلا تخصيص: fn_worker_due بيخصمها، وv_ui_worker_receipts بيوزّعها
   على أقدم الإيصالات. لكن fn_period_due (قطعة) كان بيجمع التخصيصات بس، فمستحق
   الفترة بيطلع أكبر من الحقيقي (شوشه: 8,005 بدل 5,005)، والتشغيل كان بيبني سطور
   الإيصالات من (المبلغ − المخصص) فيحسب إيصالًا مغطّى بالسلفة كأنه مفتوح، فيوزّع
   النقد على إيصال مدفوع أصلًا ثم تنزلق السلفة إلى إيصال آخر.

   الجديد:
     1. fn_receipt_advance(uuid) — نصيب السلفة من إيصال واحد، بنفس قاعدة الـview
        (السلفة تأكل الإيصالات بالترتيب الزمني). التعريف الواحد في مكان واحد.
     2. fn_period_due — بيخصم نصيب السلفة من إيصالات الفترة.
     3. rpc_post_monthly_salaries — سطورها من الصافي (المبلغ − المخصص − السلفة).

   التراجع: إعادة الدالتين من 0114 و0113، وإسقاط fn_receipt_advance.
   ========================================================================== */

begin;

/* نصيب السلفة من إيصال واحد. نفس حساب v_ui_worker_receipts حرفيًا؛ اختبار
   056 بيقارن الاتنين صف بصف عشان ما يحصلش انحراف بينهم. */
create or replace function public.fn_receipt_advance(p_receipt uuid)
returns numeric
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  with target as (
    select wr.id, wr.amount, wr.receipt_date, wa.employee_id,
           public.fn_receipt_paid(wr.id) as paid
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wr.id = p_receipt
  ),
  totals as (
    select t.employee_id,
           greatest(0,
             coalesce((select sum(wp.amount)
                         from public.worker_payments wp
                        where wp.employee_id = t.employee_id
                          and wp.status = 'active'), 0)
             - coalesce((select sum(a.amount)
                           from public.worker_payment_allocations a
                           join public.worker_payments wp on wp.id = a.payment_id
                           join public.work_receipts wr on wr.id = a.receipt_id
                           join public.work_assignments wa on wa.id = wr.assignment_id
                          where wa.employee_id = t.employee_id
                            and wp.status = 'active'), 0)) as unallocated
      from target t
  ),
  before as (
    select coalesce(sum(wr.amount), 0) as amount_before
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join target t on t.employee_id = wa.employee_id
     where (wr.receipt_date, wr.id) < (t.receipt_date, t.id)
  )
  select public.fn_money(greatest(0, least(t.amount - t.paid,
                                           o.unallocated - b.amount_before)))
    from target t, totals o, before b;
$$;

/* داخلي: بيتنادى من الدوال المالكة بس، مش من المتصفح (اختبار 020). */
revoke all on function public.fn_receipt_advance(uuid) from public, anon, authenticated;
grant execute on function public.fn_receipt_advance(uuid) to service_role;

create or replace function public.fn_period_due(
  p_employee uuid,
  p_from     date,
  p_to       date
)
returns table (
  pay_basis    text,
  earned       numeric,
  already_paid numeric,
  due          numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term    public.employee_pay_terms;
  v_basis   text;
  v_piece   numeric := 0;
  v_alloc   numeric := 0;
  v_adv     numeric := 0;
  v_prepaid numeric := 0;
begin
  v_term  := public.fn_pay_term(p_employee, p_to, null);
  v_basis := coalesce(v_term.pay_basis, 'piece');

  /* نصيب السلفة من إيصالات الفترة: السلفة دفعة بلا تخصيص، فتخصيصات الإيصالات
     وحدها بتحسبها مدفوعة غلط وتخلي مستحق الفترة أكبر من الحقيقي. */
  select coalesce(sum(wr.amount), 0),
         coalesce(sum(public.fn_receipt_paid(wr.id)), 0),
         coalesce(sum(public.fn_receipt_advance(wr.id)), 0)
    into v_piece, v_alloc, v_adv
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = p_employee
     and wr.receipt_date between p_from and p_to;

  v_piece := v_piece + public.fn_fixed_pay_accrued(p_employee, p_from, p_to);

  /* المدفوع على الفترة: تخصيصات إيصالات الفترة (قطعة) + دفعات الفترة الثابتة
     التي لا تخصيص لها. الدفعات اليدوية بلا فترة يغطيها سقف fn_worker_due
     داخل تشغيل الرواتب. */
  select coalesce(sum(wp.amount), 0) into v_prepaid
    from public.worker_payments wp
   where wp.employee_id = p_employee
     and wp.status = 'active'
     and wp.period_from = p_from
     and wp.period_to = p_to
     and not exists (
       select 1 from public.worker_payment_allocations a where a.payment_id = wp.id
     );

  pay_basis    := v_basis;
  earned       := public.fn_money(coalesce(v_piece, 0));
  already_paid := public.fn_money(coalesce(v_alloc, 0) + coalesce(v_adv, 0)
                                  + coalesce(v_prepaid, 0));
  due          := public.fn_money(greatest(0, coalesce(v_piece, 0)
                                            - coalesce(v_alloc, 0) - coalesce(v_adv, 0)
                                            - coalesce(v_prepaid, 0)));
  return next;
end;
$$;

CREATE OR REPLACE FUNCTION public.rpc_post_monthly_salaries(p_month date, p_account uuid DEFAULT NULL::uuid, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
  if v_to > public.fn_today() then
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
               public.fn_money(wr.amount - public.fn_receipt_paid(wr.id)
                               - coalesce(public.fn_receipt_advance(wr.id), 0)) as open_amount
          from public.work_receipts wr
          join public.work_assignments wa on wa.id = wr.assignment_id
         where wa.employee_id = v_emp.id
           and wr.receipt_date between v_from and v_to
           and wr.amount - public.fn_receipt_paid(wr.id)
               - coalesce(public.fn_receipt_advance(wr.id), 0) > 0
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
$function$;

commit;
