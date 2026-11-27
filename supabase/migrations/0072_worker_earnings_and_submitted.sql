-- 0072 — الصنايعي يشوف أجره على الشغل المقبول، وتاب «اللي سلّمته».
--
-- قبل الهجرة دي شاشة «شغلي» كانت بتعرض أجر متوقّع بس:
-- piece_rate × quantity، أي العدد المسلَّم قبل المراجعة. الرقم ده مش أجر —
-- هو أقصى أجر ممكن. الصنايعي كان بيسلّم 40 قطعة، رئيس العمال يقبل 36 ويرفض
-- 4، والشاشة تفضل تقول 40 × السعر. الفرق بيظهر في القبض فقط، وده اللي بيخلق
-- الخلاف على أرض المصنع.
--
-- v_worker_due بيحسب earned من work_receipts.amount، وده بيتحسب في
-- fn_receipt_amount من p_accepted وحده. فالرقم الصحيح موجود أصلًا في القاعدة؛
-- الناقص إن الشاشة توصله. الـRPC هنا بيضيف:
--
--   earned_accepted   إجمالي الأجر على المقبول (نفس رقم v_worker_due)
--   pending_amount    أجر متوقّع للشغل اللي اتسلّم ومستني اعتماد
--   submitted[]       كل تسليم سجّله هو، مقبول/مرفوض/مرتجع، وأجره
--
-- submitted بتقرا work_receipts مباشرةً (مش assignment.status) لأن الاستلام
-- بيفضل open لما الصنايعي بيسلّم بنفسه — الحالة بتتغير لما رئيس العمال يعتمد.
-- الاعتماد نفسه هو work_receipts.created_at، وده اللي بيتحسب عليه الأجر.
--
-- التاب في الواجهة بيقرا من نفس الـRPC، فمفيش استعلام تاني ولا صلاحية زيادة.

create or replace function public.rpc_my_work()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_emp    uuid;
  v_crafts text[];
  v_earned numeric;
begin
  select p.employee_id, e.craft_stages
    into v_emp, v_crafts
    from public.profiles p
    join public.employees e on e.id = p.employee_id
   where p.id = auth.uid() and p.is_active;

  if v_emp is null then
    perform public.fn_raise('E_NO_EMPLOYEE_LINKED', 'your login is not linked to an employee card');
  end if;

  /* الأجر المقبول: نفس تعريف v_worker_due، محسوب هنا للصنايعي نفسه فقط. */
  select coalesce(sum(wr.amount), 0) into v_earned
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = v_emp;

  return jsonb_build_object(
    'employee_id', v_emp,
    'pay_basis', 'piece',

    /* الأجر الفعلي اللي استحقه — على المقبول فقط. */
    'earned_accepted', public.fn_money(v_earned),

    /* شغل سلّمه ومستني اعتماد: الأجر المتوقّع لو اتقبل كله. */
    'pending_amount', public.fn_money(coalesce((
      select sum(wa.rate * wa.quantity)
        from public.work_assignments wa
       where wa.employee_id = v_emp
         and wa.status = 'open'
         and exists (select 1 from public.work_receipts wr
                      where wr.assignment_id = wa.id)
    ), 0)),

    /* كل تسليم سجّله هو — ده تاب «اللي سلّمته». */
    'submitted', coalesce((
      select jsonb_agg(jsonb_build_object(
               'receipt_id',    wr.id,
               'assignment_id', wa.id,
               'bundle_id',     wa.bundle_id,
               'bundle_code',   b.op_code,
               'order_id',      b.order_id,
               'order_code',    o.code,
               'model_name',    o.model,
               'size',          b.size,
               'colour',        b.color,
               'colour_label',  b.color,
               'stage_code',    wa.stage_code,
               'stage_name',    s.name_ar,
               'quantity',      wa.quantity,
               'accepted',      wr.accepted,
               'rejected',      wr.rejected,
               'rework',        wr.rework,
               'piece_rate',    wa.rate,
               'amount',        public.fn_money(wr.amount),
               'receipt_date',  wr.receipt_date,
               'approved_at',   wr.created_at
             ) order by wr.created_at desc)
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
      join public.bundles b on b.id = wa.bundle_id
      join public.production_orders o on o.id = b.order_id
      left join public.production_order_stages s
             on s.order_id = b.order_id and s.stage_code = wa.stage_code
      where wa.employee_id = v_emp
    ), '[]'::jsonb),

    /* Ready, unclaimed, not already finished, and in this worker's craft. */
    'available', coalesce((
      select jsonb_agg(row_to_json(q) order by q.stage_seq, q.bundle_code)
      from (
        select
          q.bundle_id,
          q.bundle_code,
          q.order_id,
          q.order_code,
          q.stage_code,
          q.stage_name,
          q.stage_seq,
          q.quantity,
          q.rate          as piece_rate,
          o.model         as model_name,
          q.size,
          q.colour_label,
          q.colour
        from public.v_ui_bundle_queue q
        join public.production_orders o on o.id = q.order_id
        where q.deps_done
          and not q.stage_done
          and not q.open_assignment
          and (
            coalesce(array_length(v_crafts, 1), 0) = 0
            or q.stage_code = any (v_crafts)
          )
      ) q
    ), '[]'::jsonb),

    /* What is in their hands: open assignments, with what they already
       submitted (if they have) so the screen can say "waiting for the foreman". */
    'holding', coalesce((
      select jsonb_agg(jsonb_build_object(
               'assignment_id', wa.id,
               'bundle_id',     wa.bundle_id,
               'bundle_code',   b.op_code,
               'order_id',      b.order_id,
               'order_code',    o.code,
               'model_name',    o.model,
               'size',          b.size,
               'colour',        b.color,
               'colour_label',  b.color,
               'quantity',      wa.quantity,
               'stage_code',    wa.stage_code,
               'stage_name',    s.name_ar,
               'piece_rate',    wa.rate,
               'assigned_at',   wa.assigned_at,
               'submitted_at',  (select max(wr.created_at) from public.work_receipts wr
                                  where wr.assignment_id = wa.id)
             ) order by wa.assigned_at desc)
      from public.work_assignments wa
      join public.bundles b on b.id = wa.bundle_id
      join public.production_orders o on o.id = b.order_id
      left join public.production_order_stages s
             on s.order_id = b.order_id and s.stage_code = wa.stage_code
      where wa.employee_id = v_emp and wa.status = 'open'
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.rpc_my_work() from public, anon;
grant execute on function public.rpc_my_work() to authenticated, service_role;
