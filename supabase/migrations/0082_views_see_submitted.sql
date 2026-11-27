-- ============================================================================
-- 0082 — الـviews تعرف إن 'submitted' شغل لسه في إيد الصنايعي
--
-- 0081 ضافت الحالة 'submitted'. كل view كان بيسأل `status = 'open'` عشان
-- يعرف «الشغل ده مع حد؟» بقى بيغلط: الشنطة اللي اتسلّمت ومستنية المراجعة
-- مش 'open'، فبتظهر كأنها مش مع حد — يعني متاحة لصنايعي تاني، وبتختفي من
-- طابور رئيس الصنايعية.
--
-- القاعدة اللي بتتطبّق هنا:
--   مع الصنايعي  = status in ('open', 'submitted')   ← open أو مستني اعتماد
--   خلص          = فيه إيصال معتمد (work_receipts)   ← ما اتغيرش
--   متاح          = مش مع حد + الاعتماديات خلصت      ← ما اتغيرش
--
-- الأهم: 'submitted' مش «خلص». الشغل اللي مستني مراجعة ما بيحرّكش الأمر
-- للمرحلة اللي بعدها، وما بيدخلش في العدّ المقبول، وما بيدفعش أجر. اللي
-- بيتغير هو مين شايل الشنطة، مش حالتها الإنتاجية.
-- ============================================================================

begin;

/* ---------------------------------------------------------------------------
   1. v_ui_bundles — عمود assigned.

   assigned معناها «الشغل ده مش متاح للتعيين». الحالة 'submitted' لسه مش
   متاحة، فبتتضاف. من غير كده الشنطة تبان حرة والواجهة تعرض زرار «تعيين»
   على شغل اتسلّم بالفعل.
   --------------------------------------------------------------------------- */
create or replace view public.v_ui_bundles as
  select b.id,
         b.order_id,
         b.op_code,
         b.op_code as code,
         b.op_code as barcode,
         b.quantity,
         b.color,
         b.color as colour,
         coalesce(nullif(btrim(b.color), ''), '—') as colour_label,
         b.size,
         b.status,
         b.created_at,
         b.updated_at,
         b.created_at::date as cut_date,
         o.code as order_code,
         o.model,
         o.model as model_name,
         c.name as customer_name,
         cs.stage_code as current_stage,
         cs.name_ar as current_stage_name,
         exists (select 1 from public.work_assignments wa
                  where wa.bundle_id = b.id
                    and wa.status in ('open', 'submitted')) as assigned,
         b.cut_id
    from public.bundles b
    join public.production_orders o on o.id = b.order_id
    left join public.customers c on c.id = o.customer_id
    left join lateral (
      select s.stage_code, s.name_ar
        from public.production_order_stages s
       where s.order_id = b.order_id
         and not exists (select 1 from public.work_receipts wr
                           join public.work_assignments wa on wa.id = wr.assignment_id
                          where wa.bundle_id = b.id and wa.stage_code = s.stage_code)
       order by s.seq
       limit 1
    ) cs on true;

/* create or replace بيسقط reloptions — لازم يتضبط تاني، وإلا الـview بيشتغل
   بصلاحية المالك ويقرا فوق RLS. الدرس من 0078. */
alter view public.v_ui_bundles set (security_invoker = true);

/* ---------------------------------------------------------------------------
   2. v_ui_order_stages — عمود in_progress.

   in_progress معناها «القطع اللي في إيد الصنايعية على المرحلة دي». الشغل
   المستني اعتماد لسه في إيد الصنايعي، فلازم يتحسب. لو استثنيناه، العدد في
   الإيد بيقل فجأة لما الصنايعي يسلّم، والشاشة تقول إن مفيش شغل شغّال.
   --------------------------------------------------------------------------- */
create or replace view public.v_ui_order_stages as
  select s.order_id,
         s.stage_code,
         s.stage_code as code,
         s.seq,
         s.name_ar,
         s.name_ar as stage_name,
         s.rate,
         s.rate as piece_price,
         s.depends_on,
         s.due_date,
         coalesce(r.accepted, 0) as accepted,
         coalesce(r.accepted, 0) as accepted_qty,
         coalesce(r.rejected, 0) as rejected,
         coalesce(r.rejected, 0) as rejected_qty,
         coalesce(r.rework, 0) as rework,
         coalesce(w.in_progress, 0) as in_progress,
         coalesce(w.in_progress, 0) as in_flight_qty,
         coalesce(cq.cut, 0) as cut_quantity,
         case
           when coalesce(r.accepted, 0) = 0 and coalesce(w.in_progress, 0) = 0 then 'pending'
           when coalesce(w.in_progress, 0) > 0 then 'in_progress'
           else 'done'
         end as status,
         not exists (
           select 1 from unnest(s.depends_on) d(d)
            where not exists (
              select 1 from public.work_receipts wr
                join public.work_assignments wa on wa.id = wr.assignment_id
                join public.bundles b on b.id = wa.bundle_id
               where b.order_id = s.order_id
                 and wa.stage_code = d.d
                 and wr.accepted > 0)
         ) as deps_done
    from public.production_order_stages s
    left join lateral (
      select sum(wr.accepted)::integer as accepted,
             sum(wr.rejected)::integer as rejected,
             sum(wr.rework)::integer as rework
        from public.work_receipts wr
        join public.work_assignments wa on wa.id = wr.assignment_id
        join public.bundles bu on bu.id = wa.bundle_id
       where bu.order_id = s.order_id and wa.stage_code = s.stage_code
    ) r on true
    left join lateral (
      select sum(wa.quantity)::integer as in_progress
        from public.work_assignments wa
        join public.bundles bu on bu.id = wa.bundle_id
       where bu.order_id = s.order_id
         and wa.stage_code = s.stage_code
         and wa.status in ('open', 'submitted')
    ) w on true
    left join lateral (
      select sum(b.quantity)::integer as cut
        from public.bundles b
       where b.order_id = s.order_id
    ) cq on true;

alter view public.v_ui_order_stages set (security_invoker = true);

/* ---------------------------------------------------------------------------
   3. v_order_stage_progress — عمود in_progress.

   نفس المنطق: القطع المستنية اعتماد لسه في الإيد، مش مقبولة ومش حرة.
   --------------------------------------------------------------------------- */
create or replace view public.v_order_stage_progress as
  select o.id as order_id,
         st.stage_code,
         st.seq,
         st.name_ar,
         st.due_date,
         coalesce((select sum(b.quantity) from public.bundles b
                    where b.order_id = o.id), 0)::integer as cut_qty,
         coalesce(sum(wr.accepted), 0)::integer as accepted,
         coalesce(sum(wr.rejected), 0)::integer as rejected,
         coalesce(sum(case when wa.status in ('open', 'submitted') then wa.quantity else 0 end),
                  0)::integer as in_progress,
         case
           when coalesce((select sum(b.quantity) from public.bundles b
                           where b.order_id = o.id), 0) > 0
           then round(
             100.0 * coalesce(sum(wr.accepted), 0)::numeric
             / (select sum(b.quantity) from public.bundles b where b.order_id = o.id)::numeric, 1)
           else 0
         end as pct
    from public.production_orders o
    join public.production_order_stages st on st.order_id = o.id
    left join public.work_assignments wa
           on wa.stage_code = st.stage_code
          and wa.bundle_id in (select b.id from public.bundles b where b.order_id = o.id)
    left join public.work_receipts wr on wr.assignment_id = wa.id
   group by o.id, st.stage_code, st.seq, st.name_ar, st.due_date;

alter view public.v_order_stage_progress set (security_invoker = true);

/* ---------------------------------------------------------------------------
   4. v_ui_bundle_queue — طابور رئيس الصنايعية.

   أهم view في الهجرة دي. قبل التعديل:
     open_assignment   = فيه استحقاق 'open'  → الشغل المستني اعتماد مش ظاهر
     stage_done        = فيه إيصال مقبول     → صح، ما اتغيرش

   النتيجة قبل التعديل: الصنايعي يسلّم، الشنطة تختفي من الطابور خالص — لا
   من «متاح» (صح) ولا من «مستني» (غلط). رئيس الصنايعية مش هيعرف إن فيه شغل
   مستنيه.

   الحل: open_assignment بقت «مع حد» (open أو submitted)، وبنضيف عمودين
   عشان الشاشة تفرّق بين الاتنين: submission_id موجود = مستني مراجعة.
   --------------------------------------------------------------------------- */
/* drop + create مش create or replace: بنضيف عمود في النص (submission_id)،
   وcreate or replace ما بيسمحش بتغيير ترتيب/أسماء الأعمدة. الـview محسوبة
   بالكامل، فإسقاطها مش بيفقد بيانات. */
drop view if exists public.v_ui_bundle_queue cascade;
create view public.v_ui_bundle_queue as
  select b.id as bundle_id,
         b.op_code as bundle_code,
         b.op_code as code,
         b.op_code as barcode,
         b.order_id,
         o.code as order_code,
         b.quantity,
         null::text as size,
         b.color as colour,
         b.color as colour_label,
         b.status as bundle_status,
         s.stage_code,
         s.name_ar as stage_name,
         s.seq as stage_seq,
         s.rate,
         coalesce((
           select bool_and(coalesce(done.accepted, 0) >= b.quantity)
             from unnest(coalesce(s.depends_on, '{}'::text[])) dep(code)
             left join lateral (
               select sum(wr.accepted) as accepted
                 from public.work_assignments wa
                 join public.work_receipts wr on wr.assignment_id = wa.id
                where wa.bundle_id = b.id and wa.stage_code = dep.code
             ) done on true
         ), true) as deps_done,
         coalesce((
           select sum(wr.accepted) >= b.quantity
             from public.work_assignments wa
             join public.work_receipts wr on wr.assignment_id = wa.id
            where wa.bundle_id = b.id and wa.stage_code = s.stage_code
         ), false) as stage_done,
         (select wa.id
            from public.work_assignments wa
           where wa.bundle_id = b.id
             and wa.stage_code = s.stage_code
             and wa.status in ('open', 'submitted')
           order by wa.assigned_at desc
           limit 1) as open_assignment_id,
         (select e.full_name
            from public.work_assignments wa
            join public.employees e on e.id = wa.employee_id
           where wa.bundle_id = b.id
             and wa.stage_code = s.stage_code
             and wa.status in ('open', 'submitted')
           order by wa.assigned_at desc
           limit 1) as current_holder,
         exists (select 1 from public.work_assignments wa
                  where wa.bundle_id = b.id
                    and wa.stage_code = s.stage_code
                    and wa.status in ('open', 'submitted')) as open_assignment,
         /* الشغل اللي مستني مراجعة: العمود ده هو اللي بيبني تاب «مستني الاعتماد». */
         (select ws.id
            from public.work_submissions ws
            join public.work_assignments wa on wa.id = ws.assignment_id
           where wa.bundle_id = b.id
             and wa.stage_code = s.stage_code
           order by ws.created_at desc
           limit 1) as submission_id,
         coalesce((
           select sum(wr.accepted)
             from public.work_assignments wa
             join public.work_receipts wr on wr.assignment_id = wa.id
            where wa.bundle_id = b.id and wa.stage_code = s.stage_code
         ), 0)::integer as accepted_qty,
         coalesce((
           select sum(wr.rejected)
             from public.work_assignments wa
             join public.work_receipts wr on wr.assignment_id = wa.id
            where wa.bundle_id = b.id and wa.stage_code = s.stage_code
         ), 0)::integer as rejected_qty
    from public.bundles b
    join public.production_orders o on o.id = b.order_id
    join public.production_order_stages s on s.order_id = b.order_id
   where b.status <> 'cancelled';

alter view public.v_ui_bundle_queue set (security_invoker = true);

/* ---------------------------------------------------------------------------
   5. rpc_assign_bundle — منع التعيين المزدوج.

   الفحص كان `status = 'open'`، فشنطة 'submitted' بقت قابلة للتعيين لصنايعي
   تاني. ده أخطر عطل ممكن من الهجرة دي: صنايعي يسلّم، وواحد تاني ياخد نفس
   الشغل، ويتعمل إيصالين على نفس القطعة.
   --------------------------------------------------------------------------- */
create or replace function public.rpc_assign_bundle(
  p_code     text,
  p_stage    text,
  p_employee uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_bundle public.bundles;
  v_rate   numeric;
  v_row    public.work_assignments;
begin
  perform public.fn_require('production.assignment.create');

  select * into v_bundle from public.bundles where op_code = p_code;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'bundle ' || p_code || ' not found');
  end if;

  select rate into v_rate from public.production_order_stages
   where order_id = v_bundle.order_id and stage_code = p_stage;
  if v_rate is null then
    perform public.fn_raise('E_INVALID', 'this stage is not part of the order plan');
  end if;

  /* 'submitted' بيتحسب «مع حد»: الشغل اتسلّم ومستني مراجعة، فمش حريته إنه
     يتعيّن تاني. */
  if exists (select 1 from public.work_assignments
              where bundle_id = v_bundle.id
                and stage_code = p_stage
                and status in ('open', 'submitted')) then
    perform public.fn_raise('E_ALREADY_ASSIGNED',
      'this bundle is already with a worker at this stage');
  end if;

  insert into public.work_assignments
    (bundle_id, stage_code, employee_id, quantity, rate, created_by)
  values
    (v_bundle.id, p_stage, p_employee, v_bundle.quantity, v_rate, auth.uid())
  returning * into v_row;

  update public.bundles set status = 'in_progress' where id = v_bundle.id;

  perform public.fn_audit('assign', 'work_assignments', v_row.id::text, null, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

revoke all on function public.rpc_assign_bundle(text, text, uuid) from public, anon;
grant execute on function public.rpc_assign_bundle(text, text, uuid) to authenticated;

commit;
