-- ============================================================================
-- 0090 — الشغل المتاح بيقول الكمية المتبقية، والتسليم بيتقرا في نفس العرض
--
-- الشكل اللي رئيس الصنايعية محتاجه:
--   • «الشغل المتاح للتسليم» — مراحل جاهزة (اللي قبلها خلص) ومفيش عليها حد،
--     وقدام كل واحدة زرار «تسليم».
--   • «متاح للاستلام» — شغل الصنايعي سلّمه ومستني قرار، وقدام كل واحدة
--     «استلام» و«اعتماد».
--
-- المشكلة اللي بيمسكها العرض: كل الكميات اللي في v_ui_bundle_queue كانت
-- quantity (كمية الشنطة) مش المتبقي. بعد 0089 الأسناد بقى بالمتبقي، لكن
-- الشاشة كانت هتفضل تقول ١٢٠ لشنطة فاضل منها ٢ — والرئيس يسلّم على ورق
-- غير اللي هيتسجل.
--
-- كمان submission_id كان بيتحسب من work_submissions بس، من غير المرفوض
-- اللي اترجع للصنايعي في التسليم نفسه — فالشاشة ما كانتش تقدر تقول
-- «اللي سلّمه الصنايعي كام» قبل القرار.
-- ============================================================================

begin;

/* الكمية المتبقية على المرحلة = كمية الشنطة - المقبول المسجل. ده نفس الأساس
   اللي 0089 بيسند عليه، فالشاشة والدالة بيقروا رقم واحد. */
drop view if exists public.v_ui_bundle_queue;

create view public.v_ui_bundle_queue as
  select b.id as bundle_id,
         b.op_code as bundle_code,
         b.op_code as code,
         b.op_code as barcode,
         b.order_id,
         o.code as order_code,
         b.quantity,
         b.size,
         b.color as colour,
         b.color as colour_label,
         b.status as bundle_status,
         s.stage_code,
         s.name_ar as stage_name,
         s.seq as stage_seq,
         s.rate,
         /* المتبقي: اللي لسه محتاج يتعمل على المرحلة دي */
         greatest(b.quantity - coalesce((
           select sum(wr.accepted)
             from public.work_assignments wa
             join public.work_receipts wr on wr.assignment_id = wa.id
            where wa.bundle_id = b.id and wa.stage_code = s.stage_code
         ), 0), 0)::integer as remaining_qty,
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
           where wa.bundle_id = b.id and wa.stage_code = s.stage_code
             and wa.status in ('open', 'submitted')
           order by wa.assigned_at desc limit 1) as open_assignment_id,
         (select e.full_name
            from public.work_assignments wa
            join public.employees e on e.id = wa.employee_id
           where wa.bundle_id = b.id and wa.stage_code = s.stage_code
             and wa.status in ('open', 'submitted')
           order by wa.assigned_at desc limit 1) as current_holder,
         /* الكمية اللي على التعيين المفتوح. rpc_receive_work بيتحقق إن
            المقبول + المرفوض + الإعادة = الرقم ده بالظبط، فالشاشة لازم
            تعرضه هو مش كمية الشنطة — وإلا نافذة الاستلام تتفتح على رقم
            السرفر يرفضه. */
         (select wa.quantity
            from public.work_assignments wa
           where wa.bundle_id = b.id and wa.stage_code = s.stage_code
             and wa.status in ('open', 'submitted')
           order by wa.assigned_at desc limit 1) as open_quantity,
         (select exists(
            select 1 from public.work_assignments wa
             where wa.bundle_id = b.id and wa.stage_code = s.stage_code
               and wa.status in ('open', 'submitted')
         )) as open_assignment,
         (select ws.id
            from public.work_submissions ws
            join public.work_assignments wa on wa.id = ws.assignment_id
           where wa.bundle_id = b.id and wa.stage_code = s.stage_code
           order by ws.created_at desc limit 1) as submission_id,
         /* اللي سلّمه الصنايعي في التسليم المنتظر — الرقم اللي الرئيس بيعتمده */
         (select ws.submitted_qty
            from public.work_submissions ws
            join public.work_assignments wa on wa.id = ws.assignment_id
           where wa.bundle_id = b.id and wa.stage_code = s.stage_code
           order by ws.created_at desc limit 1) as submitted_qty,
         (select ws.rejected_qty
            from public.work_submissions ws
            join public.work_assignments wa on wa.id = ws.assignment_id
           where wa.bundle_id = b.id and wa.stage_code = s.stage_code
           order by ws.created_at desc limit 1) as submitted_rejected_qty,
         (select ws.submit_date
            from public.work_submissions ws
            join public.work_assignments wa on wa.id = ws.assignment_id
           where wa.bundle_id = b.id and wa.stage_code = s.stage_code
           order by ws.created_at desc limit 1) as submit_date,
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
         ), 0)::integer as rejected_qty,
         /* سعر القطعة اللي الشاشة بتعرضه. rate فوق هو سعر المرحلة من الخطة،
            وده نفسه؛ بنسيب الاتنين لأن شاشات قديمة بتقرا piece_price. */
         s.rate as piece_price
    from public.bundles b
    join public.production_orders o on o.id = b.order_id
    join public.production_order_stages s on s.order_id = b.order_id
   where b.status <> 'cancelled';

alter view public.v_ui_bundle_queue set (security_invoker = true);
grant select on public.v_ui_bundle_queue to authenticated, service_role;

commit;
