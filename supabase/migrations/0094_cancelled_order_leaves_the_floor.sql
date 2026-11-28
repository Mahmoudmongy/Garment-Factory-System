-- ============================================================================
-- 0094 — الأمر الملغي/المقفول بيخرج من الأرض
--
-- المشكلة اللي المستخدم شافها: بيلغي أمر الإنتاج، والشغل بتاعه بيفضل ظاهر
-- عند الصنايعية. السبب إن v_ui_bundle_queue كان بيفلتر على حالة *الشنطة*
-- (b.status <> 'cancelled') وبس — ولا مرة بصّ على production_orders.status.
-- وrpc_my_work بيسحب «المتاح» و«اللي في إيده» من العرض ده، فالشغل بيفضل
-- موجود في التلات تابات.
--
-- الشنطة نفسها بتفضل موجودة (التاريخ ما بيمسحش)، لكنها مش شغل حيّ: الأمر
-- اللي صاحبه اتلغى أو خلص مش شغل تتعامل عليه. الشرط هنا هو نفسه اللي
-- المستخدم قصده: «الأمر ملغي يعني الشغل خلص».
--
-- كمان rpc_assign_bundle كان بيسند شنطة من أمر ملغي من غير ما يشتكي: كان
-- بيتحقق من المرحلة والسعر (اللي بييجوا من الخطة) وبس. الحارس في العرض مش
-- كفاية — الإسناد بيكتب، ولازم يترفض في القاعدة مش في الشاشة.
-- ============================================================================

begin;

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
   /* الشنطة الملغية مش شغل، والأمر الملغي/المقفول مش أرضية شغل. */
   where b.status <> 'cancelled'
     and o.status = 'open';
alter view public.v_ui_bundle_queue set (security_invoker = true);
grant select on public.v_ui_bundle_queue to authenticated, service_role;

/* الأمر لازم يكون مفتوح. المقفول خلص شغله، والملغي اتلغى. الاتنين مش
   أرضية شغل. */
create or replace function public.rpc_assign_bundle(
  p_code     text,
  p_stage    text,
  p_employee uuid,
  p_key      text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_bundle    public.bundles;
  v_order     public.production_orders;
  v_rate      numeric;
  v_row       public.work_assignments;
  v_hash      text;
  v_prev      jsonb;
  v_done      integer;
  v_remaining integer;
begin
  perform public.fn_require('production.assignment.create');

  v_hash := md5(coalesce(p_code, '') || '|' || coalesce(p_stage, '')
                || '|' || coalesce(p_employee::text, ''));
  if p_key is not null then
    select public.fn_replay('rpc_assign_bundle', p_key, v_hash) into v_prev;
    if v_prev is not null then return v_prev; end if;
  end if;

  select * into v_bundle from public.bundles where op_code = p_code;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'bundle ' || p_code || ' not found');
  end if;

  select * into v_order from public.production_orders where id = v_bundle.order_id;
  if v_order.status <> 'open' then
    perform public.fn_raise('E_ORDER_NOT_OPEN',
      case v_order.status when 'cancelled' then 'the order was cancelled'
                          else 'the order is closed' end);
  end if;

  select rate into v_rate from public.production_order_stages
   where order_id = v_bundle.order_id and stage_code = p_stage;
  if v_rate is null then
    perform public.fn_raise('E_INVALID', 'this stage is not part of the order plan');
  end if;

  /* 'submitted' بيتحسب «مع حد» */
  if exists (select 1 from public.work_assignments
              where bundle_id = v_bundle.id
                and stage_code = p_stage
                and status in ('open', 'submitted')) then
    perform public.fn_raise('E_ALREADY_ASSIGNED',
      'this bundle is already with a worker at this stage');
  end if;

  select coalesce(sum(wr.accepted), 0) into v_done
    from public.work_assignments wa
    join public.work_receipts wr on wr.assignment_id = wa.id
   where wa.bundle_id = v_bundle.id
     and wa.stage_code = p_stage;

  v_remaining := v_bundle.quantity - v_done;

  if v_remaining <= 0 then
    perform public.fn_raise('E_STAGE_DONE',
      'this stage already received the whole quantity — nothing left to assign');
  end if;

  insert into public.work_assignments
    (bundle_id, stage_code, employee_id, quantity, rate, created_by)
  values
    (v_bundle.id, p_stage, p_employee, v_remaining, v_rate, auth.uid())
  returning * into v_row;

  update public.bundles set status = 'in_progress' where id = v_bundle.id;

  perform public.fn_audit('assign', 'work_assignments', v_row.id::text, null, to_jsonb(v_row));

  if p_key is not null then
    perform public.fn_remember('rpc_assign_bundle', p_key, v_hash, to_jsonb(v_row));
  end if;

  return to_jsonb(v_row);
end;
$$;

revoke all on function public.rpc_assign_bundle(text, text, uuid, text) from public;
grant execute on function public.rpc_assign_bundle(text, text, uuid, text) to authenticated, service_role;

/* rpc_my_work: «المتاح» و«اللي في إيده» بيقروا من العرض، فبقوا مظبوطين
   لوحدهم. «المعلّق» كان بيقرا من work_submissions مباشرة — ومن غير فلتر
   كان بيعرض شغل أمر ملغي ومستني اعتماد. الفلتر هنا صريح.

   الشغل اللي على أمر ملغي *مش* بيتشال بصمت: بيتنقل لتاب 'cancelled' عشان
   الصنايعي يعرف ليه الشغل اختفى ومستحقه إيه. حذف صامت معناه إن حد بيشتغل
   ومش عارف إن شغله اتلغى. */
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

  /* المعتمد بس هو الأجر — حتى لو الأمر بعده اتلغى. الشغل اتعمل، وحسابه
     مش من حق الإلغاء يمسحه. */
  select coalesce(sum(wr.amount), 0) into v_earned
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = v_emp;

  return jsonb_build_object(
    'employee_id', v_emp,
    'pay_basis', 'piece',
    'earned_accepted', public.fn_money(v_earned),

    /* مستني مراجعة — على أوامر مفتوحة بس. */
    'pending_amount', public.fn_money(coalesce((
      select sum(wa.rate * ws.submitted_qty)
        from public.work_submissions ws
        join public.work_assignments wa on wa.id = ws.assignment_id
        join public.bundles b on b.id = wa.bundle_id
        join public.production_orders o on o.id = b.order_id
       where wa.employee_id = v_emp
         and o.status = 'open'
    ), 0)),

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

    /* مستني الاعتماد — على أوامر مفتوحة. */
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
        and o.status = 'open'
    ), '[]'::jsonb),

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

    /* في إيده: على أوامر مفتوحة. */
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
        and o.status = 'open'
    ), '[]'::jsonb),

    /* شغل كان في إيده وأمره اتلغى أو اتقفل وهو لسه ماسكه. مش شغل حيّ —
       بس عليه فلوس أو شغل اتعمل، فبيتعرض بقى عشان ما يختفيش من غير سبب.
       الأجر المعتمد بيظهر في earned_accepted زي ما هو. */
    'halted', coalesce((
      select jsonb_agg(jsonb_build_object(
               'assignment_id', wa.id,
               'bundle_code',   b.op_code,
               'order_code',    o.code,
               'order_status',  o.status,
               'model_name',    o.model,
               'stage_name',    s.name_ar,
               'quantity',      wa.quantity,
               'piece_rate',    wa.rate,
               'status',        wa.status,
               'halted_at',     o.closed_at
             ) order by o.closed_at desc nulls last)
      from public.work_assignments wa
      join public.bundles b on b.id = wa.bundle_id
      join public.production_orders o on o.id = b.order_id
      left join public.production_order_stages s
             on s.order_id = b.order_id and s.stage_code = wa.stage_code
      where wa.employee_id = v_emp
        and wa.status in ('open', 'submitted')
        and o.status <> 'open'
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.rpc_my_work() from public, anon;
grant execute on function public.rpc_my_work() to authenticated, service_role;

/* الإلغاء كان بيقف عند الشغل 'open' وبس. الشغل 'submitted' — يعني الصنايعي
   سلّم ومستني اعتماد — كان بيعدّي: الأمر بيتلغي، والسطر بيفضل معلّق، والشغل
   بيختفي من الشاشة قبل ما حد يعتمده. النتيجة إن الصنايعي بيشتغل ومش بيقبض.

   القرار: الإلغاء يترفض طول ما فيه شغل مسلّم ومستني قرار. اللي عايز يلغي
   بيعتمد أو يرفض الشغل الأول — ثانيتين شغل، وبعدها الإلغاء بيمشي. الرفض
   أرحم من مستحق بيضيع. */
create or replace function public.rpc_cancel_production_order(
  p_id     uuid,
  p_reason text,
  p_key    text default null
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.production_orders;
  v_new public.production_orders;
begin
  perform public.fn_require('production.order.cancel');

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.production_orders where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_old.status = 'cancelled' then
    perform public.fn_raise('E_ALREADY_VOID', 'this order is already cancelled');
  end if;
  if exists (select 1 from public.work_assignments wa
              join public.bundles b on b.id = wa.bundle_id
             where b.order_id = p_id and wa.status = 'open') then
    perform public.fn_raise('E_HAS_OPEN_WORK', 'there is work in progress on this order');
  end if;
  if exists (select 1 from public.work_assignments wa
              join public.bundles b on b.id = wa.bundle_id
             where b.order_id = p_id and wa.status = 'submitted') then
    perform public.fn_raise('E_HAS_UNREVIEWED_WORK',
      'a worker handed in work on this order and it has not been reviewed yet');
  end if;

  update public.production_orders set status = 'cancelled', closed_at = now()
   where id = p_id returning * into v_new;

  perform public.fn_audit('cancel', 'production_orders', p_id::text,
                          to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

revoke all on function public.rpc_cancel_production_order(uuid, text, text) from public;
grant execute on function public.rpc_cancel_production_order(uuid, text, text) to authenticated, service_role;

commit;
