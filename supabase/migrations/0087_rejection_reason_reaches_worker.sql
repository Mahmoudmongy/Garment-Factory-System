-- ============================================================================
-- 0087 — سبب الرفض يوصل للصنايعي
--
-- 0085 حفظ أسباب الرفض على التسليم نفسه، لكن rpc_reject_submission بيمسح
-- التسليم لما بيرجّع الشغل للصنايعي. يعني السبب كان بيتكتب في سجل التعديلات
-- وبس، والصنايعي يلاقي الشغل رجع في إيده من غير ما يعرف يصلّح إيه.
--
-- الحل: السبب يتخزّن على التعيين نفسه (work_assignments.reject_reason).
-- trigger على التعيين بيمسحه أول ما الحالة تتغيّر عن 'open' — يعني لما
-- الصنايعي يعيد التسليم أو الشغل يتعتمد، السبب القديم ما يفضلش معلّم.
-- rpc_my_work بيرجّعه مع الشغل اللي في إيده عشان شاشته تعرضه.
-- ============================================================================

begin;

/* نص حر مش FK: عقد rpc_reject_submission من 0081 بيقبل أي سبب نصّي، و
   شاشة رئيس الصنايعية بتبعت كود من reject_reasons. لو حطّينا FK هنا،
   أي سبب حر كان هيترفض — وده تغيير في العقد مش إصلاح. reasonAr بترجع
   الكود عربي، وأي نص تاني بيرجع زي ما هو. */
alter table public.work_assignments
  add column if not exists reject_reason text;

comment on column public.work_assignments.reject_reason is
  'آخر سبب رفض رجّع الشغل للصنايعي. بيتفضّى تلقائيًا لما الحالة تسيب open.';

/* أسباب الرفض قاموس ثابت (٦ صفوف) بيختار منه الصنايعي وقت التسليم، ولازم
   يقراه عشان يفهم الشغل رجع ليه. السياسة القديمة كانت محتاجة
   production.order.view، ودور الصنايعي مش عنده — فالقائمة كانت بتظهر فاضية
   والسبب الإنجليزي بيوصل بدل العربي. نفس منطق label_settings في 0056. */
drop policy if exists read_reject_reasons on public.reject_reasons;
create policy read_reject_reasons on public.reject_reasons
  for select to authenticated using (true);

create or replace function public.fn_clear_reject_reason()
returns trigger
language plpgsql
as $$
begin
  if new.status <> 'open' then
    new.reject_reason := null;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_clear_reject_reason on public.work_assignments;
create trigger trg_clear_reject_reason
  before update of status on public.work_assignments
  for each row execute function public.fn_clear_reject_reason();

/* نفس توقيع 0081/0083، والفرق الوحيد إن الرفض بيسجّل السبب على التعيين
   قبل ما يمسح التسليم. */
create or replace function public.rpc_reject_submission(
  p_assignment uuid,
  p_reason     text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_sub    public.work_submissions;
begin
  perform public.fn_require('production.receive');

  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;

  if v_assign.status <> 'submitted' then
    perform public.fn_raise('E_INVALID', 'only a submitted assignment can be rejected');
  end if;

  if coalesce(btrim(p_reason), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'a reason is required to send work back');
  end if;

  select * into v_sub from public.work_submissions where assignment_id = p_assignment;

  delete from public.work_submissions where assignment_id = p_assignment;
  update public.work_assignments
     set status = 'open',
         reject_reason = p_reason
   where id = p_assignment;

  perform public.fn_audit('reject_submission', 'work_assignments', p_assignment::text,
                          to_jsonb(v_sub), null, p_reason, null);

  return jsonb_build_object('assignment_id', p_assignment, 'status', 'open',
                            'reject_reason', p_reason);
end;
$$;

revoke all on function public.rpc_reject_submission(uuid, text) from public, anon;
grant execute on function public.rpc_reject_submission(uuid, text) to authenticated, service_role;

/* rpc_my_work زي 0083 بالحرف + reject_reason في الشغل اللي في إيده. */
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
       submitted_at من التسليم مش من الإيصال — الإيصال مش موجود لسه.
       reject_reason بيفضل موجود طول ما الحالة 'open'، فالصنايعي يشوف
       الشغل رجع ليه ليه. */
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
               'reject_reason', wa.reject_reason,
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
grant execute on function public.rpc_my_work() to authenticated, service_role;

commit;
