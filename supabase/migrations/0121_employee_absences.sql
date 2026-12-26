-- ============================================================================
-- 0121 — أيام غياب للأجور الثابتة (شهري/أسبوعي/يومي)
--
-- الأجر الشهري والأسبوعي كان بيتحسب على كل أيام الفترة من غير خصم غياب،
-- فالصنايعي اللي يغيب يوم كان بياخد الشهر كامل. الجدول ده بيسجل الغياب
-- بتاريخه، وfn_fixed_pay_accrued بتخصمه من استحقاق الفترة.
--
-- اليومي أصلاً بيتحسب من أيام الحضور؛ تسجيل الغياب له بيوثّق الحالة ويمنع
-- ازدواج حضور وغياب في نفس اليوم (كل RPC بيمسح التاني).
-- ============================================================================
begin;

create table if not exists public.employee_absences (
  id           uuid primary key default gen_random_uuid(),
  employee_id  uuid not null references public.employees (id) on delete cascade,
  absence_date date not null,
  days         numeric(4,2) not null default 1 check (days > 0 and days <= 1),
  notes        text,
  created_by   uuid,
  created_at   timestamptz not null default now(),
  unique (employee_id, absence_date)
);

create index if not exists employee_absences_date_idx
  on public.employee_absences (employee_id, absence_date);

create or replace function public.fn_absence_days(
  p_employee uuid,
  p_from     date,
  p_to       date
)
returns numeric
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(sum(a.days), 0)
    from public.employee_absences a
   where a.employee_id = p_employee
     and a.absence_date >= p_from
     and a.absence_date < p_to;
$$;

revoke all on function public.fn_absence_days(uuid, date, date) from public, anon, authenticated;
grant execute on function public.fn_absence_days(uuid, date, date) to service_role;

-- نفس احتساب 0114، مع خصم أيام الغياب من أيام الشهر/الأسبوع.
create or replace function public.fn_fixed_pay_accrued(
  p_employee uuid,
  p_from     date,
  p_to       date
)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term    record;
  v_start   date;
  v_end     date;
  v_total   numeric := 0;
  v_m       date;
  v_m_end   date;
  v_os      date;
  v_oe      date;
  v_days    numeric;
  v_abs     numeric;
begin
  if p_from is null or p_to is null or p_to < p_from then
    return 0;
  end if;

  for v_term in
    select t.pay_basis, t.monthly_salary, t.weekly_salary, t.daily_wage,
           t.effective_from,
           lead(t.effective_from) over (order by t.effective_from) as next_from
      from public.employee_pay_terms t
     where t.employee_id = p_employee
       and t.stage_key is null
       and t.effective_from <= p_to
     order by t.effective_from
  loop
    v_start := greatest(v_term.effective_from, p_from);
    v_end   := least(coalesce(v_term.next_from, p_to + 1), p_to + 1);
    if v_end <= v_start then
      continue;
    end if;

    if v_term.pay_basis = 'monthly' and coalesce(v_term.monthly_salary, 0) > 0 then
      /* الشهر يُقسَّم على أيامه، والغياب يُخصم من الأيام المستحقة. */
      v_m := date_trunc('month', v_start)::date;
      while v_m < v_end loop
        v_m_end := (v_m + interval '1 month')::date;
        v_os := greatest(v_start, v_m);
        v_oe := least(v_end, v_m_end);
        if v_oe > v_os then
          v_abs := public.fn_absence_days(p_employee, v_os, v_oe);
          v_total := v_total + coalesce(v_term.monthly_salary, 0)
                     * greatest(0, (v_oe - v_os)::numeric - v_abs)
                     / extract(day from (v_m_end - interval '1 day'))::numeric;
        end if;
        v_m := v_m_end;
      end loop;

    elsif v_term.pay_basis = 'weekly' and coalesce(v_term.weekly_salary, 0) > 0 then
      v_abs := public.fn_absence_days(p_employee, v_start, v_end);
      v_total := v_total + coalesce(v_term.weekly_salary, 0)
                 * greatest(0, (v_end - v_start)::numeric - v_abs) / 7.0;

    elsif v_term.pay_basis = 'daily' and coalesce(v_term.daily_wage, 0) > 0 then
      select coalesce(sum(a.days), 0) into v_days
        from public.employee_attendance a
       where a.employee_id = p_employee
         and a.work_date >= v_start
         and a.work_date < v_end;
      v_total := v_total + coalesce(v_term.daily_wage, 0) * v_days;
    end if;
  end loop;

  return public.fn_money(v_total);
end;
$$;

revoke all on function public.fn_fixed_pay_accrued(uuid, date, date) from public, anon, authenticated;
grant execute on function public.fn_fixed_pay_accrued(uuid, date, date) to service_role;

-- تسجيل الغياب: اليومي/الشهري/الأسبوعي فقط، وبلا يوم مستقبلي.
create or replace function public.rpc_mark_absence(
  p_employee uuid,
  p_date     date,
  p_days     numeric default 1,
  p_notes    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row  public.employee_absences;
  v_term public.employee_pay_terms;
begin
  perform public.fn_require('worker.payroll.manage');

  if p_employee is null or p_date is null then
    perform public.fn_raise('E_REQUIRED', 'employee and absence date are required');
  end if;
  if p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'cannot record absence in the future');
  end if;
  if coalesce(p_days, 0) <= 0 or coalesce(p_days, 0) > 1 then
    perform public.fn_raise('E_INVALID', 'absence days must be between 0 and 1');
  end if;
  if not exists (select 1 from public.employees where id = p_employee) then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  v_term := public.fn_pay_term(p_employee, p_date, null);
  if v_term is null or coalesce(v_term.pay_basis, 'piece') = 'piece' then
    perform public.fn_raise('E_INVALID', 'absence is recorded for fixed-wage workers only');
  end if;

  /* الحضور والغياب ما ييجوش في نفس اليوم. */
  delete from public.employee_attendance
   where employee_id = p_employee and work_date = p_date;

  insert into public.employee_absences
    (employee_id, absence_date, days, notes, created_by)
  values
    (p_employee, p_date, p_days, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  on conflict (employee_id, absence_date) do update
    set days = excluded.days,
        notes = excluded.notes,
        created_by = excluded.created_by
  returning * into v_row;

  perform public.fn_audit('mark_absence', 'employee_absences', v_row.id::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

revoke all on function public.rpc_mark_absence(uuid, date, numeric, text) from public, anon;
grant execute on function public.rpc_mark_absence(uuid, date, numeric, text) to authenticated, service_role;

create or replace function public.rpc_delete_absence(
  p_employee uuid,
  p_date     date
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.employee_absences;
begin
  perform public.fn_require('worker.payroll.manage');

  if p_employee is null or p_date is null then
    perform public.fn_raise('E_REQUIRED', 'employee and absence date are required');
  end if;

  delete from public.employee_absences
   where employee_id = p_employee and absence_date = p_date
  returning * into v_row;

  if not found then
    return jsonb_build_object('deleted', false);
  end if;

  perform public.fn_audit('delete_absence', 'employee_absences', v_row.id::text, to_jsonb(v_row), null);
  return jsonb_build_object('deleted', true);
end;
$$;

revoke all on function public.rpc_delete_absence(uuid, date) from public, anon;
grant execute on function public.rpc_delete_absence(uuid, date) to authenticated, service_role;

-- تسجيل الحضور يمسح غياب نفس اليوم، عشان الحالتين ما يتجمعوش.
create or replace function public.rpc_mark_attendance(
  p_employee uuid,
  p_date     date,
  p_days     numeric default 1,
  p_notes    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.employee_attendance;
begin
  perform public.fn_require('worker.payroll.manage');

  if coalesce(p_days, 0) <= 0 or coalesce(p_days, 0) > 1 then
    perform public.fn_raise('E_INVALID', 'days must be between 0 and 1');
  end if;
  if p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'cannot record attendance in the future');
  end if;

  delete from public.employee_absences
   where employee_id = p_employee and absence_date = p_date;

  insert into public.employee_attendance
    (employee_id, work_date, days, notes, created_by)
  values
    (p_employee, p_date, p_days, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  on conflict (employee_id, work_date) do update
    set days = excluded.days, notes = excluded.notes
  returning * into v_row;

  return to_jsonb(v_row);
end;
$$;

-- قراءة مباشرة للأدوار اللي عندها صلاحية الأجور؛ الكتابة من الـRPC فقط.
alter table public.employee_absences enable row level security;
grant select on public.employee_absences to authenticated;
drop policy if exists read_employee_absences on public.employee_absences;
create policy read_employee_absences on public.employee_absences
  for select to authenticated
  using (public.has_permission('worker.payroll.view'));

commit;
