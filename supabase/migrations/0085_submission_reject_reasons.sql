-- ============================================================================
-- 0085 — سبب الرفض في التسليم ما يضيعش
--
-- شاشة الصنايعي بتبعت p_reject_reasons مع التسليم، لأن الشغل المرفوض لازم
-- يبقى معروف سببه قبل ما رئيس الصنايعية يشوفه. توقيع rpc_submit_work في
-- 0081 كان بيقبل p_notes بس، فالمعامل كان بيترمي بصمت — نفس عيب p_reason
-- اللي كان في rpc_receive_work.
--
-- الحل: عمود أسباب على التسليم نفسه، بنفس شكل work_receipt_rejects. الفرق
-- إن ده تسجيل مبدئي من الصنايعي، ورئيس الصنايعية مش ملزم بيه — وقت الاعتماد
-- هو اللي بيسجّل الأسباب النهائية على الإيصال.
-- ============================================================================

begin;

create table if not exists public.work_submission_rejects (
  submission_id uuid not null references public.work_submissions(id) on delete cascade,
  reason_code   text not null references public.reject_reasons(code),
  qty           integer not null check (qty > 0),
  primary key (submission_id, reason_code)
);

alter table public.work_submission_rejects enable row level security;

/* نفس سياسة التسليم الأم: بتتقرا مع التسليم اللي هي تابعة له. */
drop policy if exists read_work_submission_rejects on public.work_submission_rejects;
create policy read_work_submission_rejects on public.work_submission_rejects
  for select using (
    exists (select 1 from public.work_submissions ws
             where ws.id = work_submission_rejects.submission_id)
  );

revoke all on public.work_submission_rejects from public, anon;
grant select on public.work_submission_rejects to authenticated, service_role;

/* إعادة تعريف الدالة بالتوقيع الكامل. drop مطلوب: تغيير قائمة المعاملات
   بيعمل دالة جديدة، والقديمة تفضل موجودة وتشتغل بالمعاملات القديمة. */
drop function if exists public.rpc_submit_work(uuid, integer, integer, integer, date, text, text);

create function public.rpc_submit_work(
  p_assignment uuid,
  p_accepted   integer,
  p_rejected   integer default 0,
  p_rework     integer default 0,
  p_date       date default null,
  p_notes      text default null,
  p_key        text default null,
  p_reject_reasons jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_row    public.work_submissions;
  v_total  integer;
  v_r      jsonb;
begin
  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;

  if not exists (
    select 1 from public.profiles p
     where p.id = auth.uid() and p.employee_id = v_assign.employee_id
  ) then
    perform public.fn_raise('E_FORBIDDEN',
      'this is not your assignment — a foreman approves work with rpc_receive_work');
  end if;

  perform public.fn_require('production.self_submit');

  if v_assign.status <> 'open' then
    perform public.fn_raise('E_INVALID',
      case v_assign.status
        when 'submitted' then 'you already submitted this — waiting for approval'
        when 'received'  then 'this assignment was already approved'
        else 'this assignment is ' || v_assign.status
      end);
  end if;

  if coalesce(p_accepted, 0) < 0
     or coalesce(p_rejected, 0) < 0
     or coalesce(p_rework, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'quantities cannot be negative');
  end if;

  v_total := coalesce(p_accepted, 0) + coalesce(p_rejected, 0) + coalesce(p_rework, 0);
  if v_total <> v_assign.quantity then
    perform public.fn_raise('E_QUANTITY_MISMATCH',
      'submitted + rejected + rework must equal ' || v_assign.quantity);
  end if;

  if coalesce(p_accepted, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'submit at least one piece');
  end if;

  insert into public.work_submissions
    (assignment_id, submitted_qty, rejected_qty, rework_qty, submit_date, notes, created_by)
  values
    (p_assignment, coalesce(p_accepted, 0), coalesce(p_rejected, 0),
     coalesce(p_rework, 0), coalesce(p_date, current_date), p_notes, auth.uid())
  returning * into v_row;

  for v_r in select * from jsonb_array_elements(coalesce(p_reject_reasons, '[]'::jsonb))
  loop
    if coalesce((v_r ->> 'qty')::integer, 0) > 0 then
      insert into public.work_submission_rejects (submission_id, reason_code, qty)
      values (v_row.id, v_r ->> 'reason_code', (v_r ->> 'qty')::integer)
      on conflict (submission_id, reason_code)
        do update set qty = public.work_submission_rejects.qty + excluded.qty;
    end if;
  end loop;

  update public.work_assignments set status = 'submitted' where id = p_assignment;

  perform public.fn_audit('submit', 'work_submissions', v_row.id::text, null, to_jsonb(v_row),
                          null, jsonb_build_object('assignment', p_assignment));

  return jsonb_build_object(
    'id', v_row.id,
    'assignment_id', p_assignment,
    'submitted_qty', v_row.submitted_qty,
    'status', 'submitted'
  );
end;
$$;

revoke all on function public.rpc_submit_work(uuid, integer, integer, integer, date, text, text, jsonb)
  from public, anon;
grant execute on function public.rpc_submit_work(uuid, integer, integer, integer, date, text, text, jsonb)
  to authenticated, service_role;

/* الأسباب في عرض التسليمات، عشان شاشة رئيس الصنايعية تشوف السبب قبل ما تقرر. */
drop view if exists public.v_ui_work_submissions;
create view public.v_ui_work_submissions as
  select ws.id,
         ws.assignment_id,
         wa.employee_id,
         e.code  as employee_code,
         e.full_name as employee_name,
         wa.bundle_id,
         b.op_code as bundle_code,
         b.order_id,
         o.code    as order_code,
         o.model   as model_name,
         b.size,
         b.color   as colour_label,
         wa.stage_code,
         st.name_ar as stage_name,
         ws.submitted_qty,
         ws.rejected_qty,
         ws.rework_qty,
         wa.rate    as piece_rate,
         public.fn_money(wa.rate * ws.submitted_qty) as expected_amount,
         ws.submit_date,
         ws.notes,
         ws.created_at,
         coalesce((
           select jsonb_agg(jsonb_build_object('reason_code', r.reason_code, 'qty', r.qty))
             from public.work_submission_rejects r
            where r.submission_id = ws.id
         ), '[]'::jsonb) as reject_reasons
    from public.work_submissions ws
    join public.work_assignments wa on wa.id = ws.assignment_id
    join public.bundles b on b.id = wa.bundle_id
    join public.production_orders o on o.id = b.order_id
    left join public.employees e on e.id = wa.employee_id
    left join public.production_order_stages st
           on st.order_id = b.order_id and st.stage_code = wa.stage_code;

alter view public.v_ui_work_submissions set (security_invoker = true);

revoke all on public.v_ui_work_submissions from public, anon;
grant select on public.v_ui_work_submissions to authenticated, service_role;

commit;
