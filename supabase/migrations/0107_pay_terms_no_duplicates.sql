-- ============================================================================
-- 0107 — منع تكاثر employee_pay_terms وإضافة replay لـ rpc_set_pay_terms.
--
-- الخلل: القيد الفريد (employee_id, effective_from, stage_key) مع
-- stage_key = NULL لا يتعارض أبدًا في PostgreSQL (NULLs distinct)، وكل
-- استدعاءات الواجهة تمرر stage_key = null — فكل حفظ كان بيضيف صفًا جديدًا
-- بدل تحديث الصف الحالي، و`ON CONFLICT ... DO UPDATE` ما كانش بيشتغل.
-- وكمان الدالة فيها p_key من 0096 بس عمرها ما نادت fn_replay/fn_remember،
-- فإعادة المحاولة كانت بتكرر نفس الإدخال.
--
-- الإصلاح:
-- 1. حذف الصفوف المكررة، والإبقاء على أحدث صف (created_at ثم id) لكل
--    (موظف، تاريخ سريان، coalesce(stage_key,'')).
-- 2. فهرس فريد إضافي على التعبير coalesce(stage_key,'') — القيد الأصلي
--    بيبقى زي ما هو لأن مستدعين تانيين (واختبارات) بيعملوا
--    ON CONFLICT (employee_id, effective_from, stage_key) بالعمدان
--    العادية وبيعتمدوا عليه في الـ inference. الفهرس التعبيري هو اللي
--    بيقفل ثغرة NULLs: بيعامل stage_key = null كقيمة واحدة، فيبقى
--    التحديث عند التعارض شغال حتى مع stage_key = null.
-- 3. fn_replay/fn_remember في rpc_set_pay_terms بنفس نمط باقي الـRPCs.
-- ============================================================================
begin;

-- 1. Dedupe: keep only the newest row per (employee, effective_from, stage).
delete from public.employee_pay_terms t
using public.employee_pay_terms k
where t.employee_id = k.employee_id
  and t.effective_from = k.effective_from
  and coalesce(t.stage_key, '') = coalesce(k.stage_key, '')
  and (k.created_at, k.id) > (t.created_at, t.id);

-- 2. Add an expression unique index that treats a null stage_key as one
--    value. The original constraint stays: other callers (and tests) use
--    plain-column ON CONFLICT targets that infer against it.
create unique index if not exists employee_pay_terms_emp_eff_stage_uniq
  on public.employee_pay_terms (employee_id, effective_from, coalesce(stage_key, ''));

-- 3. rpc_set_pay_terms with idempotent replay (signature unchanged from 0096).
create or replace function public.rpc_set_pay_terms(
  p_employee       uuid,
  p_pay_basis      text,
  p_piece_rate     numeric default 0,
  p_monthly_salary numeric default 0,
  p_weekly_salary  numeric default 0,
  p_daily_wage     numeric default 0,
  p_stage_key      text default null,
  p_effective_from date default null,
  p_notes          text default null,
  p_key            text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.employee_pay_terms;
  v_on  date := coalesce(p_effective_from, current_date);
  v_hash text := public.fn_request_hash(jsonb_build_object(
                   'employee', p_employee, 'pay_basis', p_pay_basis,
                   'piece_rate', coalesce(p_piece_rate, 0),
                   'monthly_salary', coalesce(p_monthly_salary, 0),
                   'weekly_salary', coalesce(p_weekly_salary, 0),
                   'daily_wage', coalesce(p_daily_wage, 0),
                   'stage_key', nullif(btrim(coalesce(p_stage_key, '')), ''),
                   'effective_from', v_on,
                   'notes', nullif(btrim(coalesce(p_notes, '')), '')));
  v_prev jsonb;
begin
  perform public.fn_require('worker.payroll.manage');

  perform 1 from public.employees where id = p_employee for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  v_prev := public.fn_replay('rpc_set_pay_terms', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p_pay_basis), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'pick how this worker is paid');
  end if;
  if p_pay_basis not in ('piece', 'monthly', 'weekly', 'daily') then
    perform public.fn_raise('E_INVALID', 'unknown pay basis');
  end if;

  /* The amount that matters must be filled in. A monthly worker with a zero
     salary is almost certainly a half-filled form, and it silently pays
     nothing at month end — worth refusing rather than discovering later. */
  if p_pay_basis = 'piece' and coalesce(p_piece_rate, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the piece rate');
  end if;
  if p_pay_basis = 'monthly' and coalesce(p_monthly_salary, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the monthly salary');
  end if;
  if p_pay_basis = 'weekly' and coalesce(p_weekly_salary, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the weekly wage');
  end if;
  if p_pay_basis = 'daily' and coalesce(p_daily_wage, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'write the daily wage');
  end if;

  insert into public.employee_pay_terms
    (employee_id, pay_basis, stage_key, piece_rate, monthly_salary,
     weekly_salary, daily_wage, effective_from, notes, created_by)
  values
    (p_employee, p_pay_basis, nullif(btrim(coalesce(p_stage_key, '')), ''),
     public.fn_money(coalesce(p_piece_rate, 0)),
     public.fn_money(coalesce(p_monthly_salary, 0)),
     public.fn_money(coalesce(p_weekly_salary, 0)),
     public.fn_money(coalesce(p_daily_wage, 0)),
     v_on, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  on conflict (employee_id, effective_from, (coalesce(stage_key, ''))) do update
    set pay_basis      = excluded.pay_basis,
        piece_rate     = excluded.piece_rate,
        monthly_salary = excluded.monthly_salary,
        weekly_salary  = excluded.weekly_salary,
        daily_wage     = excluded.daily_wage,
        notes          = excluded.notes
  returning * into v_row;

  perform public.fn_audit('set_pay_terms', 'employee_pay_terms', v_row.id::text,
                          null, to_jsonb(v_row));
  perform public.fn_remember('rpc_set_pay_terms', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

commit;
