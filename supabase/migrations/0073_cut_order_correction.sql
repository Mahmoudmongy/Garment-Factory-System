/* ============================================================================
   0073 — أمر القص بقى كيان، والتعديل بقى عليه هو مش على الشنطة.

   المشكلة: «اللي اتقص» مكانش مسجّل. كان مشتق بـ sum(bundles.quantity)، فأي
   تصحيح كان لازم يعدّل شنطة شنطة. وده غلط في المستوى: القصّار بيقول «قصّيت
   100»، والشنط اللي طلعت 98. الفرق ده مش غلطة في شنطة — هو رقم على مستوى
   أمر القص نفسه، والمرجع بيسجّله كده.

   اللي بتعمله الهجرة:
   • cut_orders: مستند لكل عملية قص، بكود ورقه وتاريخ ومنفّذ، وبيعرف
     p_declared_qty (اللي القصّار قاله) و p_cut_qty (مجموع الشنط اللي طلعت).
     الفرق بينهم هو الفاقد، وبيتسجّل صراحةً مش بيتحسب.
   • bundles.cut_id: كل شنطة بتعرف أمر القص اللي طلّعها.
   • rpc_execute_cutting بقت بتعمل أمر قص واحد وتلزق فيه الشنط.
   • rpc_correct_cut_order: تعديل أمر القص كوحدة — بيغيّر أعداد الشنط
     الموجودة، ويضيف شنط جديدة، ويلغي شنطة، ويحدّث العدد المعلن، كله في
     معاملة واحدة، وبيرفض لو أي شنطة عليها شغل مستلم أو مصروف أجره.
   • v_ui_cut_orders: شاشة أوامر القص.

   التراجع للخلف: الشنط القديمة مالهاش cut_id. الهجرة بتعمل لكل أمر تشغيل
   فيه شنط أمر قص واحد «مرحّل» بيضمها، بتاريخ أقدم شنطة فيها، عشان الشاشة
   تبقى كاملة من أول يوم ومفيش شنطة معلّقة في الليمبو.

   الفاقد مش بيتخصم من قماش ولا بيتحوّل لمصروف. تسجيله رقم على المستند،
   وتفسيره المحاسبي قرار مالك المصنع (زي scrap في 0062).
   ========================================================================== */

begin;

-- ------------------------------------------------------------------ المستند
create table if not exists public.cut_orders (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique,
  order_id      uuid not null references public.production_orders (id) on delete cascade,
  cut_date      date not null default current_date,
  declared_qty  integer not null default 0 check (declared_qty >= 0),
  notes         text,
  status        text not null default 'active'
                  check (status in ('active', 'corrected', 'cancelled')),
  correction_count integer not null default 0 check (correction_count >= 0),
  is_backfilled boolean not null default false,
  idempotency_key text,
  request_hash    text,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_by    uuid,
  updated_at    timestamptz not null default now()
);

create index if not exists cut_orders_order_idx
  on public.cut_orders (order_id, cut_date desc);
create index if not exists cut_orders_date_idx
  on public.cut_orders (cut_date desc);

drop trigger if exists cut_orders_touch on public.cut_orders;
create trigger cut_orders_touch
  before update on public.cut_orders
  for each row execute function public.fn_touch();

alter table public.bundles
  add column if not exists cut_id uuid references public.cut_orders (id) on delete set null;

create index if not exists bundles_cut_idx on public.bundles (cut_id);

/* ------------------------------------------------------------------ الترحيل
   كل أمر تشغيل فيه شنط من غير أمر قص بيتعملّه مستند واحد. declared_qty =
   مجموع الشنط، لأن مفيش رقم معلن محفوظ من قبل — اختراع رقم هالك للتاريخ
   هيبقى كذب على المستخدم. is_backfilled بيفرّقهم في الشاشة. */
insert into public.cut_orders (code, order_id, cut_date, declared_qty, status,
                               is_backfilled, created_at, notes)
select public.fn_next_code('CUT', 4),
       b.order_id,
       min(b.created_at)::date,
       sum(b.quantity)::integer,
       'active',
       true,
       min(b.created_at),
       'مرحّل من الشنط القديمة — مفيش رقم معلن محفوظ'
  from public.bundles b
 where b.cut_id is null
   and b.status <> 'cancelled'
 group by b.order_id
having sum(b.quantity) > 0;

update public.bundles b
   set cut_id = c.id
  from public.cut_orders c
 where c.order_id = b.order_id
   and c.is_backfilled
   and b.cut_id is null
   and b.status <> 'cancelled';

-- ------------------------------------------------------------------ الأمان
alter table public.cut_orders enable row level security;

drop policy if exists cut_orders_read on public.cut_orders;
create policy cut_orders_read on public.cut_orders
  for select to authenticated
  using (public.has_permission('production.order.view'));

revoke all on table public.cut_orders from public, anon, authenticated;
grant select on table public.cut_orders to authenticated, service_role;

/* v_ui_bundles بقت بتعرف أمر القص بتاعها. الواجهة بتقرا الشنط من الـview ده،
   فمن غير العمود ده الشاشة مش هتعرف تجمّع الشنط تحت مستندها. */
create or replace view public.v_ui_bundles as
  select
    b.id,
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
    (exists (select 1 from public.work_assignments wa
              where wa.bundle_id = b.id and wa.status = 'open')) as assigned,
    b.cut_id
  from public.bundles b
  join public.production_orders o on o.id = b.order_id
  left join public.customers c on c.id = o.customer_id
  left join lateral (
    select s.stage_code, s.name_ar
      from public.production_order_stages s
     where s.order_id = b.order_id
       and not exists (
         select 1
           from public.work_receipts wr
           join public.work_assignments wa on wa.id = wr.assignment_id
          where wa.bundle_id = b.id
            and wa.stage_code = s.stage_code)
     order by s.seq
     limit 1
  ) cs on true;

-- ------------------------------------------------------------------ العرض
create or replace view public.v_ui_cut_orders as
  select
    c.id,
    c.code,
    c.order_id,
    o.code            as order_code,
    o.model           as model_name,
    cu.name           as customer_name,
    c.cut_date,
    c.declared_qty,
    coalesce(b.bundle_count, 0) as bundle_count,
    coalesce(b.cut_qty, 0)      as cut_qty,
    c.declared_qty - coalesce(b.cut_qty, 0) as variance_qty,
    coalesce(b.has_work, false) as has_work,
    c.status,
    c.correction_count,
    c.is_backfilled,
    c.notes,
    c.created_at,
    c.updated_at
  from public.cut_orders c
  join public.production_orders o on o.id = c.order_id
  left join public.customers cu on cu.id = o.customer_id
  left join lateral (
    select count(*)::integer as bundle_count,
           sum(x.quantity)::integer as cut_qty,
           /* نفس قاعدة rpc_correct_cut_order بالحرف: استلام القص نفسه مش
              «شغل» بيقفل التعديل — القص هو اللي بيتعدّل. لو حسبناه هنا،
              أي قص عادي بيتقفل فورًا ومحدش يقدر يصحّحه أبدًا. */
           bool_or(exists (
             select 1
               from public.work_assignments wa
               join public.work_receipts wr on wr.assignment_id = wa.id
              where wa.bundle_id = x.id
                and wa.stage_code <> 'cut'
           )) as has_work
      from public.bundles x
     where x.cut_id = c.id
       and x.status <> 'cancelled'
  ) b on true;

-- ------------------------------------------------------------------ التنفيذ
-- التوقيع القديم (٤ معاملات) لازم يختفي: النداء بـ p_order وp_bundles بس
-- هيبقى غامض بين الاتنين، وPostgres هيرفضه بدل ما يختار.
drop function if exists public.rpc_execute_cutting(uuid, jsonb, date, text);

/* نفس توقيع rpc_execute_cutting، مع p_declared_qty اختياري. لما ييجي فاضي
   بنساويه بمجموع الشنط، فالنداءات القديمة تفضل شغالة بنفس النتيجة. */
create or replace function public.rpc_execute_cutting(
  p_order        uuid,
  p_bundles      jsonb,
  p_date         date default null,
  p_key          text default null,
  p_declared_qty integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order    public.production_orders;
  v_b        jsonb;
  v_seq      integer := 0;
  v_code     text;
  v_size     text;
  v_ids      uuid[] := '{}';
  v_total    integer := 0;
  v_cut      integer := 0;
  v_new_id   uuid;
  v_emp      uuid;
  v_cut_rate numeric := 0;
  v_has_cut  boolean := false;
  v_assign   uuid;
  v_qty      integer;
  v_doc      public.cut_orders;
  v_declared integer;
  v_replay   jsonb;
begin
  perform public.fn_require('production.cutting.execute');

  select * into v_order from public.production_orders where id = p_order;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_order.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'only open orders can be cut');
  end if;
  if jsonb_array_length(coalesce(p_bundles, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one bundle');
  end if;

  for v_b in select * from jsonb_array_elements(p_bundles)
  loop
    if coalesce((v_b ->> 'quantity')::integer, 0) <= 0 then
      perform public.fn_raise('E_INVALID', 'bundle quantity must be greater than zero');
    end if;
    v_total := v_total + (v_b ->> 'quantity')::integer;
  end loop;

  select coalesce(sum(b.quantity), 0)
    into v_cut
    from public.bundles b
   where b.order_id = p_order
     and b.status <> 'cancelled';

  if v_cut + v_total > v_order.quantity then
    perform public.fn_raise(
      'E_QTY_EXCEEDS_ORDER',
      format('الأمر فيه %s قطعة، اتقص منهم %s، والباقي %s — مينفعش تقص %s',
             v_order.quantity, v_cut, v_order.quantity - v_cut, v_total));
  end if;

  /* العدد المعلن: اللي القصّار قاله. لو مش موجود، مجموع الشنط.
     مينفعش يكون أقل من الشنط اللي طلعت فعلًا — ده مش فاقد، ده رقم ناقص. */
  v_declared := coalesce(p_declared_qty, v_total);
  if v_declared < v_total then
    perform public.fn_raise(
      'E_QTY_MISMATCH',
      format('العدد المعلن %s أقل من الشنط اللي طلعت %s', v_declared, v_total));
  end if;

  v_replay := public.fn_replay('rpc_execute_cutting', p_key,
    md5(coalesce(p_order::text, '') || coalesce(p_bundles::text, '')
        || coalesce(v_declared::text, '')));
  if v_replay is not null then
    return v_replay;
  end if;

  insert into public.cut_orders (code, order_id, cut_date, declared_qty, created_by,
                                 idempotency_key, request_hash)
  values (public.fn_next_code('CUT', 4), p_order, coalesce(p_date, current_date),
          v_declared, auth.uid(),
          p_key, md5(coalesce(p_bundles::text, '') || coalesce(v_declared::text, '')))
  returning * into v_doc;

  /* اللي بينفّذ القص دلوقتي. لو حسابه مربوط بكارت موظف، القص يتسجل باسمه
     وبسعر المرحلة في الأمر ده — مش سعر ثابت. */
  select p.employee_id into v_emp
    from public.profiles p
   where p.id = auth.uid();

  select true, s.rate into v_has_cut, v_cut_rate
    from public.production_order_stages s
   where s.order_id = p_order
     and s.stage_code = 'cut'
   limit 1;

  for v_b in select * from jsonb_array_elements(p_bundles)
  loop
    v_seq := v_seq + 1;
    v_size := nullif(btrim(coalesce(v_b ->> 'size', '')), '');
    v_code := coalesce(nullif(btrim(coalesce(v_b ->> 'code', '')), ''),
                       public.fn_bundle_code(p_order, v_size));

    insert into public.bundles (order_id, op_code, quantity, color, size,
                                cut_id, created_by)
    values (p_order, v_code, (v_b ->> 'quantity')::integer,
            nullif(btrim(coalesce(v_b ->> 'color', '')), ''),
            v_size, v_doc.id, auth.uid())
    returning id into v_new_id;

    v_ids := array_append(v_ids, v_new_id);

    /* استلام القص. work_assignments.employee_id إجباري وبـFK على employees،
       فلو مفيش كارت موظف بنسيب القص من غير استلام — الشنط تتعمل، والقص
       يظهر في طابور القصاصين لحد ما حد يستلمه. */
    if v_has_cut and v_emp is not null then
      v_qty := (v_b ->> 'quantity')::integer;

      insert into public.work_assignments
        (bundle_id, stage_code, employee_id, quantity, rate, status, created_by)
      values
        (v_new_id, 'cut', v_emp, v_qty,
         coalesce(v_cut_rate, 0), 'open', auth.uid())
      returning id into v_assign;

      insert into public.work_receipts
        (assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
      values
        (v_assign, v_qty, 0, 0,
         public.fn_money(v_qty * coalesce(v_cut_rate, 0)),
         coalesce(p_date, current_date), auth.uid());

      update public.work_assignments set status = 'received' where id = v_assign;
    end if;
  end loop;

  perform public.fn_audit('cut', 'production_orders', p_order::text, null,
    jsonb_build_object('cut_order', v_doc.code, 'bundles', v_seq,
                       'pieces', v_total, 'declared', v_declared));

  v_replay := jsonb_build_object(
    'cut_order', v_doc.code, 'cut_order_id', v_doc.id,
    'bundles', v_seq, 'pieces', v_total, 'declared', v_declared,
    'variance', v_declared - v_total, 'bundle_ids', to_jsonb(v_ids));

  perform public.fn_remember('rpc_execute_cutting', p_key,
    md5(coalesce(p_bundles::text, '') || coalesce(v_declared::text, '')), v_replay);

  return v_replay;
end;
$$;

revoke all on function public.rpc_execute_cutting(uuid, jsonb, date, text, integer)
  from public, anon;
grant execute on function public.rpc_execute_cutting(uuid, jsonb, date, text, integer)
  to authenticated, service_role;

-- ------------------------------------------------------------------ التعديل
/* تعديل أمر القص كوحدة. p_lines هو الشكل النهائي المطلوب، مش فرق:
     [{"bundle_id": "<uuid>", "quantity": 40},   -- تعديل شنطة موجودة
      {"quantity": 30, "color": "أبيض", "size": "L"}]  -- شنطة جديدة
   أي شنطة موجودة في المستند ومش في p_lines بتتلغي (لو مالهاش شغل).

   ليه الشكل النهائي مش الفرق: الواجهة بتعرض الجدول كله وتعدّل فيه، فإرسال
   الحالة النهائية بيمنع أي التباس لو الاتنين عدّلوا في نفس الوقت — الـhash
   بيتقارن والقيمة الأخيرة هي اللي تكسب.

   الحراسات:
   • استلام شغل من صنايعي على أي مرحلة **بعد القص** بيقفل التعديل على الشنطة.
     الأجر اتحسب على العدد القديم، وتغييره بعده بيخلق فرق مش مسجّل.
     استلام القص نفسه مش بيقفل: القص هو اللي بيتعدّل، وأجره بيتحسب تاني على
     العدد الجديد في نفس المعاملة. لو قفلناه بيه، التعديل كان هيبقى مستحيل
     في أي مصنع بيربط حساب القصّار بكارت موظف.
   • مجموع الشنط ما يعدّيش كمية الأمر المتفق عليها مع العميل.
   • العدد المعلن ما يقلّش عن مجموع الشنط — الفرق فاقد، والفاقد السالب كذب.
   • الأمر المقفول أو الملغي مينفعش يتعدّل. */
create or replace function public.rpc_correct_cut_order(
  p_cut_order uuid,
  p_lines     jsonb,
  p_declared  integer default null,
  p_reason    text default null,
  p_key       text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_doc      public.cut_orders;
  v_order    public.production_orders;
  v_reason   text;
  v_replay   jsonb;
  v_line     jsonb;
  v_keep     uuid[] := '{}';
  v_total    integer := 0;
  v_declared integer;
  v_bnd      public.bundles;
  v_qty      integer;
  v_bid      uuid;
  v_size     text;
  v_new      uuid;
  v_other    integer;
  v_removed  integer := 0;
  v_added    integer := 0;
  v_updated  integer := 0;
  v_before   jsonb;
  v_emp      uuid;
  v_cut_rate numeric := 0;
  v_has_cut  boolean := false;
  v_assign   uuid;
begin
  perform public.fn_require('production.cutting.execute');

  select * into v_doc from public.cut_orders where id = p_cut_order;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'أمر القص مش موجود');
  end if;
  if v_doc.status = 'cancelled' then
    perform public.fn_raise('E_INVALID', 'أمر القص ملغي — مفيش حاجة تتعدّل');
  end if;

  select * into v_order from public.production_orders where id = v_doc.order_id;
  if v_order.status <> 'open' then
    perform public.fn_raise('E_INVALID',
      'أمر التشغيل مقفول — التعديل بيتوقف مع الإقفال');
  end if;

  if jsonb_typeof(coalesce(p_lines, 'null'::jsonb)) <> 'array' then
    perform public.fn_raise('E_REQUIRED', 'ابعت الشنط بالشكل النهائي');
  end if;

  select p.employee_id into v_emp from public.profiles p where p.id = auth.uid();

  select true, s.rate into v_has_cut, v_cut_rate
    from public.production_order_stages s
   where s.order_id = v_doc.order_id
     and s.stage_code = 'cut'
   limit 1;

  v_reason := nullif(btrim(coalesce(p_reason, '')), '');

  v_replay := public.fn_replay('rpc_correct_cut_order', p_key,
    md5(coalesce(p_cut_order::text, '') || coalesce(p_lines::text, '')
        || coalesce(p_declared::text, '')));
  if v_replay is not null then
    return v_replay;
  end if;

  /* حالة المستند قبل التعديل، للسجل. */
  select jsonb_agg(jsonb_build_object('code', b.op_code, 'quantity', b.quantity)
                   order by b.op_code)
    into v_before
    from public.bundles b
   where b.cut_id = p_cut_order
     and b.status <> 'cancelled';

  /* ---- المرور الأول: تحقق من كل سطر قبل أي كتابة. */
  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_bid := nullif(btrim(coalesce(v_line ->> 'bundle_id', '')), '')::uuid;
    v_qty := coalesce((v_line ->> 'quantity')::integer, 0);

    if v_qty <= 0 then
      perform public.fn_raise('E_QTY_POSITIVE', 'عدد القطع لازم يكون أكبر من صفر');
    end if;

    if v_bid is not null then
      select * into v_bnd from public.bundles where id = v_bid;
      if not found then
        perform public.fn_raise('E_BUNDLE_NOT_FOUND', 'شنطة مش موجودة');
      end if;
      if v_bnd.cut_id is distinct from p_cut_order then
        perform public.fn_raise('E_INVALID',
          'الشنطة ' || v_bnd.op_code || ' مش تابعة لأمر القص ده');
      end if;
      if v_bnd.status = 'cancelled' then
        perform public.fn_raise('E_INVALID',
          'الشنطة ' || v_bnd.op_code || ' ملغية');
      end if;

      /* شغل أي مرحلة بعد القص بيقفل العدد. استلام القص نفسه مستثنى: القص هو
         اللي بيتعدّل، وأجره بيتحسب تاني على العدد الجديد. */
      if exists (
        select 1
          from public.work_assignments wa
          join public.work_receipts wr on wr.assignment_id = wa.id
         where wa.bundle_id = v_bid
           and wa.stage_code <> 'cut'
      ) then
        perform public.fn_raise('E_BUNDLE_HAS_WORK',
          'الشنطة ' || v_bnd.op_code || ' عليها شغل مستلم — مينفعش عددها يتعدّل');
      end if;

      if v_bid = any (v_keep) then
        perform public.fn_raise('E_INVALID',
          'الشنطة ' || v_bnd.op_code || ' مكررة في الطلب');
      end if;

      v_keep := array_append(v_keep, v_bid);
    end if;

    v_total := v_total + v_qty;
  end loop;

  /* ---- الحراسة على مستوى الأمر: الشنط التانية في نفس أمر التشغيل. */
  select coalesce(sum(b.quantity), 0)::integer
    into v_other
    from public.bundles b
   where b.order_id = v_doc.order_id
     and b.status <> 'cancelled'
     and b.cut_id is distinct from p_cut_order;

  if v_other + v_total > v_order.quantity then
    perform public.fn_raise('E_OVER_ORDER_QUANTITY',
      format('مجموع الشنط هيبقى %s والكمية المتفق عليها %s',
             v_other + v_total, v_order.quantity));
  end if;

  /* ---- إلغاء الشنط اللي اتشالت من الطلب. */
  for v_bnd in
    select * from public.bundles
     where cut_id = p_cut_order
       and status <> 'cancelled'
       and not (id = any (v_keep))
  loop
    if exists (
      select 1
        from public.work_assignments wa
        join public.work_receipts wr on wr.assignment_id = wa.id
       where wa.bundle_id = v_bnd.id
         and wa.stage_code <> 'cut'
    ) then
      perform public.fn_raise('E_BUNDLE_HAS_WORK',
        'الشنطة ' || v_bnd.op_code || ' عليها شغل مستلم — مينفعش تتشال');
    end if;

    /* أجر القص المرتبط بالشنطة لازم يمشي معاها. لو الأجر اتصرف فعلًا (عليه
       تخصيص في قبض) مينفعش نلمسه — بنرفض بدل ما نكسر حساب الصندوق. */
    if exists (
      select 1
        from public.work_assignments wa
        join public.worker_payment_allocations wpa on wpa.receipt_id in (
          select wr.id from public.work_receipts wr where wr.assignment_id = wa.id)
       where wa.bundle_id = v_bnd.id
         and wa.stage_code = 'cut'
    ) then
      perform public.fn_raise('E_BUNDLE_HAS_WORK',
        'أجر قص الشنطة ' || v_bnd.op_code || ' اتصرف — مينفعش تتشال');
    end if;

    delete from public.work_receipts
     where assignment_id in (select wa.id from public.work_assignments wa
                              where wa.bundle_id = v_bnd.id
                                and wa.stage_code = 'cut');
    delete from public.work_assignments
     where bundle_id = v_bnd.id
       and stage_code = 'cut';

    /* ملغية مش محذوفة: الكود ممكن يكون مطبوع على ليبل ملزوق. */
    update public.bundles
       set status = 'cancelled', updated_at = now()
     where id = v_bnd.id;
    v_removed := v_removed + 1;
  end loop;

  /* ---- تعديل الموجود وإضافة الجديد. */
  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_bid := nullif(btrim(coalesce(v_line ->> 'bundle_id', '')), '')::uuid;
    v_qty := (v_line ->> 'quantity')::integer;

    if v_bid is not null then
      update public.bundles
         set quantity = v_qty, updated_at = now()
       where id = v_bid
         and quantity <> v_qty;
      if found then
        v_updated := v_updated + 1;

        /* أجر القص بيتحسب على العدد، فالعدد الجديد بيسحب أجره معاه. */
        update public.work_assignments
           set quantity = v_qty
         where bundle_id = v_bid
           and stage_code = 'cut';

        update public.work_receipts wr
           set accepted = v_qty,
               amount = public.fn_money(v_qty * wa.rate)
          from public.work_assignments wa
         where wa.id = wr.assignment_id
           and wa.bundle_id = v_bid
           and wa.stage_code = 'cut';
      end if;
    else
      v_size := nullif(btrim(coalesce(v_line ->> 'size', '')), '');
      insert into public.bundles (order_id, op_code, quantity, color, size,
                                  cut_id, created_by)
      values (v_doc.order_id,
              public.fn_bundle_code(v_doc.order_id, v_size),
              v_qty,
              nullif(btrim(coalesce(v_line ->> 'color', '')), ''),
              v_size, p_cut_order, auth.uid())
      returning id into v_new;
      v_added := v_added + 1;

      /* الشنطة الجديدة بتاخد أجر قص زي أي شنطة طلعت من القص. نفس شرط التنفيذ:
         لازم كارت موظف ومرحلة قص بسعر. */
      if v_has_cut and v_emp is not null then
        insert into public.work_assignments
          (bundle_id, stage_code, employee_id, quantity, rate, status, created_by)
        values (v_new, 'cut', v_emp, v_qty, coalesce(v_cut_rate, 0), 'open', auth.uid())
        returning id into v_assign;

        insert into public.work_receipts
          (assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
        values (v_assign, v_qty, 0, 0,
                public.fn_money(v_qty * coalesce(v_cut_rate, 0)),
                v_doc.cut_date, auth.uid());

        update public.work_assignments set status = 'received' where id = v_assign;
      end if;
    end if;
  end loop;

  /* ---- العدد المعلن. لو مش مبعوت بيفضل زي ما هو، بس ما يقلّش عن الشنط. */
  v_declared := coalesce(p_declared, v_doc.declared_qty);
  if v_declared < v_total then
    perform public.fn_raise('E_QTY_MISMATCH',
      format('العدد المعلن %s أقل من الشنط اللي طلعت %s', v_declared, v_total));
  end if;

  update public.cut_orders
     set declared_qty = v_declared,
         status = 'corrected',
         correction_count = correction_count + 1,
         updated_by = auth.uid()
   where id = p_cut_order
  returning * into v_doc;

  perform public.fn_audit('cut_correct', 'cut_orders', p_cut_order::text, v_before,
    jsonb_build_object('cut_order', v_doc.code, 'declared', v_declared,
                       'pieces', v_total, 'added', v_added,
                       'updated', v_updated, 'removed', v_removed,
                       'reason', v_reason));

  v_replay := jsonb_build_object(
    'cut_order', v_doc.code, 'declared', v_declared, 'pieces', v_total,
    'variance', v_declared - v_total, 'added', v_added,
    'updated', v_updated, 'removed', v_removed,
    'correction_count', v_doc.correction_count);

  perform public.fn_remember('rpc_correct_cut_order', p_key,
    md5(coalesce(p_lines::text, '') || coalesce(v_declared::text, '')), v_replay);

  return v_replay;
end;
$$;

revoke all on function public.rpc_correct_cut_order(uuid, jsonb, integer, text, text)
  from public, anon;
grant execute on function public.rpc_correct_cut_order(uuid, jsonb, integer, text, text)
  to authenticated, service_role;

commit;
