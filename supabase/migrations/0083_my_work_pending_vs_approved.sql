-- ============================================================================
-- 0083 — شاشة الصنايعي تفرّق بين «مستني الاعتماد» و«معتمد»
--
-- rpc_my_work كانت بتقول للصنايعي إن الشغل اللي في إيده «مستحق» بمجرد ما
-- يسجّل استلام. دلوقتي بقى فيه خطوتين، فالرقم لازم يتغير معناه:
--
--   earned_accepted  = اللي اتعتمد فعلًا (من work_receipts)   ← فلوس مستحقة
--   pending_amount   = اللي سلّمه ومستني مراجعة               ← مش فلوس لسه
--
-- pending_amount قبل كده كانت بتجمع شغل 'open' عنده إيصال. الشرط ده مستحيل
-- يتحقق: rpc_receive_work بتحوّل الحالة لـ'received' في نفس المعاملة اللي
-- بتكتب فيها الإيصال. فكانت بترجع صفر دايمًا، والرقم اللي الشاشة بتعرضه
-- («مستني اعتماد») كان بيطلع من حسبة تانية في الواجهة. دلوقتي بقى ليه مصدر
-- واحد: work_submissions.
--
-- holding كمان بقت تشمل 'submitted' — الشغل المستني مراجعة لسه في إيد
-- الصنايعي، ومش صح يختفي من شاشته وهو لسه مسؤول عنه.
-- ============================================================================

begin;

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

  /* المعتمد بس هو الأجر. نفس تعريف v_worker_due عشان الشاشتين ما يتخالفوش. */
  select coalesce(sum(wr.amount), 0) into v_earned
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = v_emp;

  return jsonb_build_object(
    'employee_id', v_emp,
    'pay_basis', 'piece',

    'earned_accepted', public.fn_money(v_earned),

    /* شغل سلّمه ومستني مراجعة — الأجر المتوقّع لو اتقبل كله. مصدره التسليمات
       المعلّقة، مش الإيصالات، لأن الإيصال معناه معتمد. */
    'pending_amount', public.fn_money(coalesce((
      select sum(wa.rate * ws.submitted_qty)
        from public.work_submissions ws
        join public.work_assignments wa on wa.id = ws.assignment_id
       where wa.employee_id = v_emp
    ), 0)),

    /* المعتمد — تاب «اللي اتقبل». */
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

    /* التسليمات المعلّقة — تاب «مستني الاعتماد». منفصل عن المعتمد عشان
       الصنايعي يشوف الفرق: ده سلّمته، وده اللي اتوافق عليه. */
    'pending', coalesce((
      select jsonb_agg(jsonb_build_object(
               'submission_id', ws.id,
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
               'submitted_qty', ws.submitted_qty,
               'rejected_qty',  ws.rejected_qty,
               'rework_qty',    ws.rework_qty,
               'piece_rate',    wa.rate,
               'expected_amount', public.fn_money(wa.rate * ws.submitted_qty),
               'submit_date',   ws.submit_date,
               'submitted_at',  ws.created_at
             ) order by ws.created_at desc)
      from public.work_submissions ws
      join public.work_assignments wa on wa.id = ws.assignment_id
      join public.bundles b on b.id = wa.bundle_id
      join public.production_orders o on o.id = b.order_id
      left join public.production_order_stages s
             on s.order_id = b.order_id and s.stage_code = wa.stage_code
      where wa.employee_id = v_emp
    ), '[]'::jsonb),

    /* متاح: مش مع حد، الاعتماديات خلصت، ومن صنعته. */
    'available', coalesce((
      select jsonb_agg(row_to_json(q) order by q.stage_seq, q.bundle_code)
      from (
        select q.bundle_id, q.bundle_code, q.order_id, q.order_code,
               q.stage_code, q.stage_name, q.stage_seq, q.quantity,
               q.rate as piece_rate, o.model as model_name,
               q.size, q.colour_label, q.colour
          from public.v_ui_bundle_queue q
          join public.production_orders o on o.id = q.order_id
         where q.deps_done
           and not q.stage_done
           and not q.open_assignment
           and (coalesce(array_length(v_crafts, 1), 0) = 0
                or q.stage_code = any (v_crafts))
      ) q
    ), '[]'::jsonb),

    /* في إيده: 'open' (لسه بيشتغل) أو 'submitted' (خلّص ومستني مراجعة).
       submitted_at من التسليم مش من الإيصال — الإيصال مش موجود لسه. */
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
               'status',        wa.status,
               'is_submitted',  wa.status = 'submitted',
               'submitted_at',  (select ws.created_at from public.work_submissions ws
                                  where ws.assignment_id = wa.id)
             ) order by wa.assigned_at desc)
      from public.work_assignments wa
      join public.bundles b on b.id = wa.bundle_id
      join public.production_orders o on o.id = b.order_id
      left join public.production_order_stages s
             on s.order_id = b.order_id and s.stage_code = wa.stage_code
      where wa.employee_id = v_emp and wa.status in ('open', 'submitted')
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.rpc_my_work() from public, anon;
grant execute on function public.rpc_my_work() to authenticated;

commit;
