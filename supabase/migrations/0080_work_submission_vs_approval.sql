-- ============================================================================
-- 0080 — التسليم مش هو الاعتماد
--
-- الواقع في المصنع: الصنايعي بيخلّص الشنطة ويسلّمها، ورئيس الصنايعية بيراجع
-- العدد والجودة بعدين. الحالتين دول مش حاجة واحدة، وبينهم وقت.
--
-- قبل الهجرة دي rpc_receive_work كانت بتعمل الاتنين في نفس اللحظة: بتسجّل
-- الاستلام، بتحسب الأجر فورًا بـfn_receipt_amount، وبتنقل الحالة لـ'received'.
-- يعني أول ما الصنايعي يدوس «تسليم»، الفلوس بقت مستحقة قبل إن حد يشوف الشغل.
-- ولإن مفيش لحظة «اتسلّم ومستني»، تاب «تم تسليمه» في أي شاشة كان هيبقى فاضي.
--
-- التصميم: work_receipts تفضل معناها «شغل معتمد» — الصف بيتكتب لما رئيس
-- الصنايعية يوافق، والأجر بيتحسب ساعتها. التسليم اللي لسه ماتراجعش بيتسجل في
-- جدول جديد، work_submissions، ومالوش أثر على الأجر ولا على المخزون ولا على
-- تقدّم الأمر.
--
-- ليه جدول جديد مش عمود حالة على work_receipts: فيه أكتر من 30 موضع في
-- القاعدة بيجمع wr.amount (v_worker_due، v_ui_workers، التقارير، التكلفة،
-- الربحية، شرائح الأوامر). لو حطيت التسليمات المعلّقة في نفس الجدول، كل موضع
-- منهم لازم يتغيّر عشان يستثنيها، وأي واحد ينسى يبقى بيدفع أجر على شغل
-- ماتوافقش عليه. الفصل بيخلّي كل التجميعات الحالية صح من غير لمس.
--
-- التراجع: drop table public.work_submissions. مفيش صف في work_receipts بيتغير.
-- ============================================================================

begin;

/* ---------------------------------------------------------------------------
   1. حالة جديدة للاستحقاق: اتسلّم ومستني مراجعة رئيس الصنايعية.

   الحالة دي لازم تمنع أي حد تاني ياخد نفس الشنطة في نفس المرحلة، عشان
   rpc_assign_bundle بيسمح بالتعيين لما مفيش 'open'. من غيره، شنطة معلّقة
   للاعتماد تتسند لصنايعي تاني، ويتعمل لها إيصالين.
   --------------------------------------------------------------------------- */
alter table public.work_assignments
  drop constraint if exists work_assignments_status_check;

alter table public.work_assignments
  add constraint work_assignments_status_check
  check (status in ('open', 'submitted', 'received', 'cancelled'));

/* ---------------------------------------------------------------------------
   2. جدول التسليمات.

   صف واحد لكل تسليم سجّله صنايعي. مالوش أجر ولا قبض ولا تأثير على الشنطة
   غير إنه بيمنع الاستلام التاني. لما يتعتمد بيتحوّل لصف في work_receipts.

   الكميات هنا هي اللي الصنايعي قال إنه سلّمها — رئيس الصنايعية ممكن يعدّلها
   وقت الاعتماد، والسجل بيفضل يقول إيه اللي اتسلّم وإيه اللي اتقبل.
   --------------------------------------------------------------------------- */
create table if not exists public.work_submissions (
  id              uuid primary key default gen_random_uuid(),
  assignment_id   uuid not null references public.work_assignments(id) on delete cascade,
  submitted_qty   integer not null check (submitted_qty > 0),
  rejected_qty    integer not null default 0 check (rejected_qty >= 0),
  rework_qty      integer not null default 0 check (rework_qty >= 0),
  submit_date     date not null default current_date,
  notes           text,
  created_by      uuid references auth.users(id),
  created_at      timestamptz not null default now(),

  /* إيصال واحد بس لكل استحقاق. التسليم التاني لنفس الاستحقاق مش تسليم،
     هو تصحيح — وله مسار تاني (الإلغاء وإعادة التسليم) عشان السجل ما يبقاش
     فيه رقمين متضاربين لنفس الشغل. */
  unique (assignment_id)
);

create index if not exists work_submissions_pending_idx
  on public.work_submissions (created_at desc);

comment on table public.work_submissions is
  'تسليم صنايعي مستني مراجعة رئيس الصنايعية. مش أجر — الأجر بيتحسب وقت الاعتماد في work_receipts.';

alter table public.work_submissions enable row level security;

/* القراءة بتحترم نفس قاعدة work_assignments: اللي عنده production.receive
   بيشوف الكل، والصنايعي بيشوف اللي هو سلّمه بس. */
drop policy if exists read_work_submissions on public.work_submissions;
create policy read_work_submissions on public.work_submissions
  for select using (
    public.has_permission('production.receive')
    or exists (
      select 1 from public.work_assignments wa
        join public.profiles p on p.employee_id = wa.employee_id
       where wa.id = work_submissions.assignment_id
         and p.id = auth.uid()
    )
  );

revoke all on public.work_submissions from public, anon;
grant select on public.work_submissions to authenticated, service_role;

/* ---------------------------------------------------------------------------
   3. عرض التسليمات للواجهة.

   الشاشة محتاجة اسم الصنايعي والشنطة والأمر والمرحلة في سطر واحد، مش 4
   استعلامات. نفس نمط v_ui_worker_receipts.

   submitted_qty هو اللي الصنايعي قاله؛ accepted_qty لسه فاضي لأنه ماتراجعش.
   --------------------------------------------------------------------------- */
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
         ws.created_at
    from public.work_submissions ws
    join public.work_assignments wa on wa.id = ws.assignment_id
    join public.bundles b on b.id = wa.bundle_id
    join public.production_orders o on o.id = b.order_id
    left join public.employees e on e.id = wa.employee_id
    left join public.production_order_stages st
           on st.order_id = b.order_id and st.stage_code = wa.stage_code;

/* create or replace مش مستخدمة فوق، بس العلم بيتضبط برضه عشان أي إعادة بناء
   بعد كده ما تسيبش الـview شغالة بصلاحية المالك. */
alter view public.v_ui_work_submissions set (security_invoker = true);

revoke all on public.v_ui_work_submissions from public, anon;
grant select on public.v_ui_work_submissions to authenticated, service_role;

commit;
