-- ============================================================================
-- 0086 — المحاسب يشوف التسليمات في شاشة الصرف
--
-- سياسة القراءة في 0080 كانت مبنية على production.receive، لأن أول من
-- بيقرا التسليمات هو رئيس الصنايعية. لكن شاشة «صرف الأجور» فيها تاب
-- «تم تسليمه» بيقرا نفس الجدول، والشاشة دي بتتفتح بـworker.payment.create.
--
-- الأدوار مختلفة: المحاسب عنده worker.payment.create ومش عنده
-- production.receive. يعني التاب كان بيطلع فاضي عنده — مش بخطأ، بل بصمت،
-- وده أسوأ: المحاسب يستنتج إن مفيش شغل مستني اعتماد ويصرف على أساس ناقص.
--
-- الصلاحية هنا للقراءة بس، وقراءة التسليم مش قرار اعتماد: القرار لسه محتاج
-- production.receive في rpc_receive_work. المحاسب بيشوف عشان يعرف، مش عشان
-- يوافق.
-- ============================================================================

begin;

drop policy if exists read_work_submissions on public.work_submissions;
create policy read_work_submissions on public.work_submissions
  for select using (
    public.has_permission('production.receive')
    or public.has_permission('worker.payment.create')
    or exists (
      select 1 from public.work_assignments wa
        join public.profiles p on p.employee_id = wa.employee_id
       where wa.id = work_submissions.assignment_id
         and p.id = auth.uid()
    )
  );

commit;
