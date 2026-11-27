/* ============================================================================
   0075 — شاشة صرف مستقلة للصنايعي.

   العَرَض اللي الشاشة دي بتصلحه: زرار «صرف» السريع في شاشة الصنايعية كان
   بينادي rpc_post_cash، وهو alias لـrpc_post_manual_transaction. الدالة دي
   بتطلّع الفلوس من الخزنة وخلاص: مفيش صف في worker_payments، ومفيش توزيع
   على الإيصالات. النتيجة إن المستحق بيفضل زي ما هو بعد الصرف، فالمستخدم
   بيصرف تاني — الفلوس بتخرج مرتين والدفتر بيقول إنه لسه مستحق له.

   الإثبات: صنايعي مستحق 472، تصرف له 200 بالمسار القديم، الخزنة تنقص 200
   وworker_payments تفضل صفر والمستحق يفضل 472.

   rpc_pay_worker موجود من 0045 وبيمشي صح: بيسجل الدفعة، بيوزّع على
   الإيصالات، وبيسجل حركة الخزنة مربوطة بالدفعة. اللي كان ناقص هو إن حد
   بينادي عليه. الشاشة الجديدة (36-worker-pay.js) بتعمله.

   الجديد هنا:
     1. v_ui_worker_receipts — الإيصالات المفتوحة لكل صنايعي، عشان الشاشة
        تعرض «على إيه» بيتصرف، مش مبلغ مجهول.
     2. صلاحية على الـview الجديدة (الدرس من 0074).
     3. لا يوجد RPC جديد: rpc_pay_worker بيكفي وموجود ومختبر.

   التراجع: drop view v_ui_worker_receipts. مفيش بيانات بتتغير.
   ========================================================================== */

begin;

/* الأعمدة اتغيّرت، فالـview بتتعمل من الأول. مفيش بيانات جوّاها — هي عرض
   محسوب، فإسقاطها وإعادة بنائها مش بيفقد حاجة. */
drop view if exists public.v_ui_worker_receipts;

/* ---------------------------------------------------------------------------
   الإيصالات اللي لسه عليها فلوس.

   المفتوح مش ببساطة «المبلغ ناقص الموزَّع»: السلفة (دفعة من غير توزيع) بتقل
   رصيد الصنايعي، لكن مابتلمسش أي إيصال. لو الـview تجاهلت ده، الإيصالات
   هتفضل تبان مفتوحة بالكامل والرصيد في مكان تاني بيقول إنه اتدفع — والشاشة
   هتعرض على المستخدم يصرف فلوس اتدفعت خلاص.

   الحل: السلفة بتتخصم من أقدم إيصال أولًا، زي ما أي دفتر حسابات بيعمل.
   س = إجمالي المدفوع للصنايعي ناقص اللي اتوزّع فعليًا. لكل إيصال بالترتيب
   الزمني، بنشوف كم من س بيتغطى قبل ما نوصل له، والباقي منه هو اللي بيتخصم.

   النتيجة: مجموع المفتوح لكل صنايعي بيساوي المستحق، فالشاشة والرصيد
   بيقولوا نفس الرقم دايمًا.
   --------------------------------------------------------------------------- */
create or replace view public.v_ui_worker_receipts as
  with alloc as (
    select wr.id,
           wr.assignment_id,
           wr.accepted,
           wr.rejected,
           wr.rework,
           wr.amount,
           wr.receipt_date,
           public.fn_receipt_paid(wr.id) as paid_amount
      from public.work_receipts wr
  ),
  per_worker as (
    select wa.employee_id,
           sum(a.paid_amount) as allocated
      from alloc a
      join public.work_assignments wa on wa.id = a.assignment_id
     group by wa.employee_id
  ),
  paid_total as (
    select wp.employee_id, sum(wp.amount) as paid
      from public.worker_payments wp
     group by wp.employee_id
  ),
  open_calc as (
    select
      a.id,
      wa.employee_id,
      a.assignment_id,
      a.accepted,
      a.rejected,
      a.rework,
      a.amount,
      a.paid_amount,
      a.receipt_date,
      /* المبلغ المدفوع اللي لسه مامتوزّعش على إيصالات (سلفة). */
      greatest(0, coalesce(pt.paid, 0) - coalesce(pw.allocated, 0)) as unallocated,
      /* مجموع مبالغ الإيصالات اللي قبله في الترتيب الزمني — السلفة بتاكل منه. */
      coalesce(sum(a.amount) over (
        partition by wa.employee_id
        order by a.receipt_date, a.id
        rows between unbounded preceding and 1 preceding
      ), 0) as amount_before
    from alloc a
    join public.work_assignments wa on wa.id = a.assignment_id
    left join per_worker pw on pw.employee_id = wa.employee_id
    left join paid_total pt on pt.employee_id = wa.employee_id
  )
  select
    o.id,
    o.employee_id,
    e.code        as employee_code,
    e.full_name   as employee_name,
    o.assignment_id,
    b.order_id,
    ord.code      as order_code,
    b.op_code     as bundle_code,
    wa.stage_code,
    s.name_ar     as stage_name,
    o.accepted,
    o.rejected,
    o.rework,
    o.amount,
    o.paid_amount,
    /* السلفة اللي بتقع على الإيصال ده: اللي فاضل منها بعد الإيصالات اللي
       قبله، بحد أقصى المتبقي على الإيصال نفسه. */
    public.fn_money(greatest(0, least(
      o.amount - o.paid_amount,
      o.unallocated - o.amount_before
    ))) as advance_applied,
    public.fn_money(greatest(0,
      o.amount - o.paid_amount
      - greatest(0, least(o.amount - o.paid_amount, o.unallocated - o.amount_before))
    )) as open_amount,
    o.receipt_date
  from open_calc o
  join public.work_assignments wa   on wa.id = o.assignment_id
  join public.bundles b             on b.id  = wa.bundle_id
  join public.production_orders ord on ord.id = b.order_id
  left join public.employees e      on e.id  = o.employee_id
  left join public.production_order_stages s
         on s.order_id = b.order_id and s.stage_code = wa.stage_code
  where o.amount - o.paid_amount > 0;

comment on view public.v_ui_worker_receipts is
  'الإيصالات اللي لسه عليها مستحقات، مع المتبقي لكل إيصال بعد خصم الموزَّع '
  'والسلف (السلفة بتتخصم من الأقدم). مجموع المفتوح للصنايعي بيساوي المستحق. '
  'الشاشة بتصرف عليها بـrpc_pay_worker عشان الدفعة تتوزّع ومفيش إيصال يتدفع مرتين.';

alter view public.v_ui_worker_receipts set (security_invoker = true);
revoke all on public.v_ui_worker_receipts from anon;
grant select on public.v_ui_worker_receipts to authenticated, service_role;

commit;
