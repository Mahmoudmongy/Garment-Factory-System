-- ============================================================================
-- 0076 — صرف الأجر يحترم أساس الأجر
--
-- المشكلة: rpc_pay_worker كان بيحسب «المستحق» من إيصالات الشغل بس:
--
--   sum(work_receipts.amount) - sum(worker_payments.amount)
--
-- ده صح للصنايعي بالقطعة، وبس. الصنايعي بالراتب الشهري أو اليومي مالوش
-- إيصالات، فالمستحق المحسوب = 0، وأي مبلغ يتصرف بيترفض بـE_OVERPAY.
-- النتيجة إن rpc_post_monthly_salaries — اللي بيستخدم fn_period_due اللي
-- بيعرف الشهري واليومي والقطعة — كان بيفشل لكل صنايعي مش بالقطعة.
--
-- الحل: المستحق بيتحسب بنفس الدالة اللي التصريف الشهري بيستخدمها،
-- fn_period_due، على فترة مفتوحة. كده «المستحق» في شاشة الصرف وكارت
-- الصنايعي والتصريف الشهري كلهم من نفس المصدر.
-- ============================================================================

create or replace function public.fn_worker_due(p_employee uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term    public.employee_pay_terms;
  v_basis   text;
  v_earned  numeric := 0;
  v_paid    numeric := 0;
  v_start   date;
  v_months  numeric;
  v_days    numeric;
begin
  /* المستحق من بداية التعاقد لحد النهارده. المدفوع هو إجمالي
     worker_payments زي ما v_ui_workers بيحسبه بالظبط — لو حسبناه
     بالتوزيعات بس، دفعة بدون توزيع (سلفة) مش هتقلل المستحق هنا بينما
     الشاشة بتعرضه مقلول، والزرار يتفتح على مبلغ والـRPC يرفضه. */
  v_term  := public.fn_pay_term(p_employee, current_date, null);
  v_basis := coalesce(v_term.pay_basis, 'piece');
  v_start := coalesce(v_term.effective_from, current_date);

  select coalesce(sum(wp.amount), 0) into v_paid
    from public.worker_payments wp where wp.employee_id = p_employee;

  if v_basis = 'piece' then
    select coalesce(sum(wr.amount), 0) into v_earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = p_employee;

  elsif v_basis = 'monthly' then
    v_months := (extract(year from current_date) - extract(year from v_start)) * 12
                + (extract(month from current_date) - extract(month from v_start)) + 1;
    v_earned := coalesce(v_term.monthly_salary, 0) * greatest(0, v_months);

  elsif v_basis = 'weekly' then
    v_earned := coalesce(v_term.weekly_salary, 0)
                * greatest(0, round((current_date - v_start + 1) / 7.0));

  elsif v_basis = 'daily' then
    select coalesce(sum(a.days), 0) into v_days
      from public.employee_attendance a
     where a.employee_id = p_employee
       and a.work_date <= current_date;
    v_earned := coalesce(v_term.daily_wage, 0) * v_days;

  else
    select coalesce(sum(wr.amount), 0) into v_earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = p_employee;
  end if;

  return public.fn_money(greatest(0, coalesce(v_earned, 0) - coalesce(v_paid, 0)));
end;
$$;

create or replace function public.rpc_pay_worker(
  p_employee uuid,
  p_amount   numeric,
  p_account  uuid,
  p_date     date default null,
  p_receipts jsonb default '[]'::jsonb,
  p_notes    text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                     'employee', p_employee, 'amount', p_amount, 'account', p_account,
                     'receipts', coalesce(p_receipts, '[]'::jsonb)));
  v_prev    jsonb;
  v_row     public.worker_payments;
  v_line    jsonb;
  v_amount  numeric := public.fn_money(coalesce(p_amount, 0));
  v_alloc   numeric := 0;
  v_left    numeric;
  v_open    numeric;
  v_due     numeric;
begin
  perform public.fn_require('worker.payment.create');

  v_prev := public.fn_replay('rpc_pay_worker', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'the payment must be more than zero');
  end if;

  /* Never pay more than is owed. The balance comes from the pay basis, not from
     receipts alone: a salaried worker has no receipts and was therefore always
     refused. */
  v_due := public.fn_worker_due(p_employee);

  if v_amount > v_due + 0.005 then
    perform public.fn_raise('E_OVERPAY',
      'the payment is more than what this worker is owed (' || v_due || ')');
  end if;

  perform public.fn_assert_funds(p_account, -v_amount);

  insert into public.worker_payments
    (code, employee_id, account_id, amount, payment_date, notes, created_by,
     idempotency_key, request_hash)
  values
    (public.fn_next_code('PAY'), p_employee, p_account, v_amount,
     coalesce(p_date, current_date), nullif(btrim(coalesce(p_notes, '')), ''),
     auth.uid(), p_key, v_hash)
  returning * into v_row;

  for v_line in select * from jsonb_array_elements(coalesce(p_receipts, '[]'::jsonb))
  loop
    v_left := public.fn_money(coalesce((v_line ->> 'amount')::numeric, 0));
    if v_left <= 0 then
      continue;
    end if;

    /* The line cannot settle more than the receipt still owes, and the sum of
       lines cannot settle more than the payment itself. Both are asserted
       instead of clamped, so a wrong caller is told rather than silently
       trimmed. */
    select wr.amount - public.fn_receipt_paid(wr.id) into v_open
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wr.id = (v_line ->> 'receipt_id')::uuid
       and wa.employee_id = p_employee;

    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'receipt does not belong to this worker');
    end if;
    if v_left > v_open + 0.005 then
      perform public.fn_raise('E_INVALID', 'the line settles more than the receipt still owes');
    end if;
    if v_alloc + v_left > v_amount + 0.005 then
      perform public.fn_raise('E_INVALID', 'the lines settle more than the payment');
    end if;

    insert into public.worker_payment_allocations (payment_id, receipt_id, amount)
    values (v_row.id, (v_line ->> 'receipt_id')::uuid, v_left);

    v_alloc := v_alloc + v_left;
  end loop;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, created_by, idempotency_key)
  values
    (p_account, coalesce(p_date, current_date), 'out', v_amount,
     'دفعة لـ ' || (select full_name from public.employees where id = p_employee),
     'worker_payment', v_row.id, auth.uid(), p_key);

  perform public.fn_audit('pay_worker', 'worker_payments', v_row.id::text, null,
                          to_jsonb(v_row) || jsonb_build_object('allocated', v_alloc));
  perform public.fn_remember('rpc_pay_worker', p_key, v_hash,
                             jsonb_build_object('id', v_row.id, 'amount', v_amount,
                                                'allocated', v_alloc));
  return jsonb_build_object('id', v_row.id, 'code', v_row.code,
                            'amount', v_amount, 'allocated', v_alloc);
end;
$$;

/* fn_worker_due داخلية: RPCs بتناديها وهي security definer، فمش محتاجة
   صلاحية مباشرة. فتحها لـauthenticated بيخالف قاعدة 020 إن الدوال
   الداخلية مش بتنفذ من العميل. */
revoke execute on function public.fn_worker_due(uuid) from public, anon, authenticated;
grant execute on function public.fn_worker_due(uuid) to service_role;
grant execute on function public.rpc_pay_worker(uuid, numeric, uuid, date, jsonb, text, text) to authenticated;
