-- ============================================================================
-- 0108 — fn_worker_due تُحسب على مدد الشروط عبر الزمن، مش على شرط النهارده بس.
--
-- الخلل (نسخة 0096): الدالة بتجيب شرط النهارده (fn_pay_term عند
-- current_date) وتعيد حساب المستحق كله على أساسه من تاريخ سريانه. فلو
-- اتغير الأجر أو الأساس، أي مستحق متراكم قبل التغيير بيختفي أو بيتحسب
-- بالسعر الجديد: علاوة مرتب شهري سارية من الشهر ده كانت بتمسح الشهور
-- اللي فاتت، وتحويل صنايعي من قطعة لشهري كان بيضيّع مستحقات القطعة.
--
-- الإصلاح: تقسيم التاريخ لمدد حسب الشروط العامة (stage_key is null)
-- السارية قبل النهارده، وكل مدة بتتحسب على أساسها:
--  - piece:   إيصالات الشغل اللي تاريخها جوه المدة (المدة الأولى من
--             -infinity، زي السلوك القديم لما يكون الشرط الوحيد قطعة).
--  - monthly: شهور المدة التقويمية × المرتب. شهر الانتقال بين مرتبين
--             شهريين بيتخصم مرة واحدة لو المدة الجديدة بدأت بعد يوم 1.
--             مع شرط واحد النتيجة مطابقة للصيغة القديمة حرفيًا.
--  - weekly:  المرتب الأسبوعي × round(أيام المدة / 7) — مطابقة للقديمة
--             مع شرط واحد.
--  - daily:   أيام الحضور جوه المدة × أجر اليوم (المدة الأولى من
--             -infinity زي القديم).
-- لو مفيش أي شرط ساري قبل النهارده: الرجوع لإيصالات الشغل كلها (قطعة)،
-- زي القديم بالظبط.
--
-- ملحوظة: fn_period_due (تشغيل المرتبات لفترة محددة) ما اتغيرتش — هي
-- بتحسب فترة واحدة بشرط نهايتها، وده سلوك مقصود لتشغيل الفترة.
-- ============================================================================
begin;

create or replace function public.fn_worker_due(p_employee uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_paid      numeric := 0;
  v_earned    numeric := 0;
  v_seg       numeric;
  v_term      record;
  v_is_first  boolean := true;
  v_prev_basis text := null;
  v_seg_start date;
  v_seg_end   date;  -- exclusive
  v_from      date;
  v_months    numeric;
  v_days      numeric;
begin
  /* المدفوع هو إجمالي الدفعات النشطة زي ما v_ui_workers بيحسبه بالظبط. */
  select coalesce(sum(wp.amount), 0) into v_paid
    from public.worker_payments wp
   where wp.employee_id = p_employee and wp.status = 'active';

  for v_term in
    select t.pay_basis,
           t.monthly_salary,
           t.weekly_salary,
           t.daily_wage,
           t.effective_from,
           lead(t.effective_from) over (order by t.effective_from) as next_from
      from public.employee_pay_terms t
     where t.employee_id = p_employee
       and t.stage_key is null
       and t.effective_from <= current_date
     order by t.effective_from
  loop
    v_seg_start := v_term.effective_from;
    v_seg_end   := least(coalesce(v_term.next_from, current_date + 1),
                         current_date + 1);
    v_from      := v_seg_start;
    if v_is_first and v_term.pay_basis in ('piece', 'daily') then
      v_from := '-infinity'::date;
    end if;

    v_seg := 0;
    if v_term.pay_basis = 'piece' then
      select coalesce(sum(wr.amount), 0) into v_seg
        from public.work_receipts wr
        join public.work_assignments wa on wa.id = wr.assignment_id
       where wa.employee_id = p_employee
         and wr.receipt_date >= v_from
         and wr.receipt_date < v_seg_end;

    elsif v_term.pay_basis = 'monthly' then
      v_months := (extract(year from (v_seg_end - 1))
                     - extract(year from v_seg_start)) * 12
                  + (extract(month from (v_seg_end - 1))
                     - extract(month from v_seg_start)) + 1;
      /* شهر الانتقال بين مرتبين شهريين اتحسب خلاص في المدة اللي فاتت. */
      if not v_is_first and v_prev_basis = 'monthly'
         and extract(day from v_seg_start) > 1 then
        v_months := v_months - 1;
      end if;
      v_seg := coalesce(v_term.monthly_salary, 0) * greatest(0, v_months);

    elsif v_term.pay_basis = 'weekly' then
      v_seg := coalesce(v_term.weekly_salary, 0)
               * round((v_seg_end - v_seg_start) / 7.0);

    elsif v_term.pay_basis = 'daily' then
      select coalesce(sum(a.days), 0) into v_days
        from public.employee_attendance a
       where a.employee_id = p_employee
         and a.work_date >= v_from
         and a.work_date < v_seg_end;
      v_seg := coalesce(v_term.daily_wage, 0) * v_days;
    end if;

    v_earned := v_earned + coalesce(v_seg, 0);
    v_prev_basis := v_term.pay_basis;
    v_is_first := false;
  end loop;

  /* مفيش شرط عام ساري قبل النهارده: القطعة من الإيصالات كلها زي القديم. */
  if v_is_first then
    select coalesce(sum(wr.amount), 0) into v_earned
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = p_employee;
  end if;

  return public.fn_money(greatest(0, coalesce(v_earned, 0) - coalesce(v_paid, 0)));
end;
$$;

commit;
