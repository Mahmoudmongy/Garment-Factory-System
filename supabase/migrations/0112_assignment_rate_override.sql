-- ============================================================================
-- 0112 — سعر المرحلة يتعدّل لكل صنايعي وقت التسليم (استثناء على التعيين)
--
-- الطلب: رئيس العمال لما يسلّم مرحلة لصنايعي، محتاج يقدر يكتب سعر القطعة
-- المتفق عليه مع *الصنايعي ده* بدل سعر الخطة العام للمرحلة، والاستثناء ده
-- يسري على التسليم/التعيين ده بس — مش يغيّر شرط أجر الصنايعي الدائم.
--
-- الوضع قبل التعديل:
--   * rpc_assign_bundle بينسخ production_order_stages.rate في
--     work_assignments.rate من غير أي طريقة لتعديله (مفيش p_rate).
--   * fn_receipt_amount بتفضّل شرط الأجر (employee_pay_terms) لو موجود،
--     وإلا بتاخد *آخر* تعيين للصنايعي على المرحلة — مش التعيين اللي
--     بيتستلم. يعني حتى لو اتعيّن سعر مخصوص، الاستلام ما كانش بيستخدمه.
--
-- التعديل:
--   1. عمود work_assignments.rate_override (افتراضي false) يميّز السعر
--      المكتوب يدويًا وقت التسليم عن سعر الخطة المنسوخ.
--   2. rpc_assign_bundle(..., p_rate) — اختياري. لو اتبعت وقيمته مختلفة عن
--      سعر الخطة، يتخزن rate_override = true. لو null أو مساوي للخطة،
--      السلوك القديم زي ما هو.
--   3. fn_receipt_amount بتاخد p_assignment اختياري. لو التعيين
--      rate_override = true، السعر المكتوب هو اللي بيحكم. غير كده الترتيب
--      القديم محفوظ: شرط أجر القطعة أولًا، وإلا سعر الخطة على نفس التعيين.
--
--   الصنايعي الشهري/الأسبوعي/اليومي ما زال بيرجع صفر — السعر بالقطعة
--   ما يخصّهوش، وقبضه من تشغيل الرواتب.
--
-- ملاحظة توافق: توقيع fn_receipt_amount بقى (uuid, text, integer, date,
-- uuid default null)؛ أي نداء قديم بأربع معاملات لسه شغّال والاستثناء بيتفعّل
-- بس لما p_assignment يتبعت. rpc_assign_bundle بقى (text, text, uuid, text,
-- numeric default null)؛ النداء بـ٣ أو ٤ معاملات لسه شغّال.
-- ============================================================================
begin;

-- ----------------------------------------------------------------------------
-- 1. عمود الاستثناء
-- ----------------------------------------------------------------------------
alter table public.work_assignments
  add column if not exists rate_override boolean not null default false;

comment on column public.work_assignments.rate_override is
  'true لما سعر القطعة اتكتب يدويًا وقت التسليم (استثناء على سعر خطة الأمر) — '
  'وقتها fn_receipt_amount بتستخدم rate ده بدل شرط الأجر/الخطة.';

-- ----------------------------------------------------------------------------
-- 2. fn_receipt_amount: الاستثناء الصريح على التعيين بياخد الأولوية
--
-- بنشيل النسخة القديمة (٤ معاملات) ونعيد التعريف بخامس اختياري عشان ما
-- يبقوش نسختين ويتضارب النداء. النداء القديم بأربع معاملات بيستخدم الافتراضي.
-- ----------------------------------------------------------------------------
drop function if exists public.fn_receipt_amount(uuid, text, integer, date);

create or replace function public.fn_receipt_amount(
  p_employee   uuid,
  p_stage      text,
  p_accepted   integer,
  p_on         date,
  p_assignment uuid default null
)
returns numeric
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_term        public.employee_pay_terms;
  v_rate        numeric;
  v_assign_rate numeric;
  v_override    boolean := false;
begin
  v_term := public.fn_pay_term(p_employee, p_on, p_stage);

  /* الأجر الثابت مش بالقطعة: الإيصال ما بيعملش استحقاق قطعة أصلاً. */
  if v_term.id is not null and v_term.pay_basis in ('monthly', 'weekly', 'daily') then
    return 0;
  end if;

  if p_assignment is not null then
    select wa.rate, wa.rate_override
      into v_assign_rate, v_override
      from public.work_assignments wa
     where wa.id = p_assignment
       and wa.employee_id = p_employee
       and wa.stage_code = p_stage;
  end if;

  /* السعر اللي اتكتب يدويًا وقت التسليم هو الاستثناء: بيغلب شرط الأجر
     وسعر الخطة مع بعض، لأن ده اتفاق الصنايعي نفسه على التسليم ده. */
  if coalesce(v_override, false) then
    v_rate := v_assign_rate;

  elsif v_term.id is not null and v_term.pay_basis = 'piece' and v_term.piece_rate > 0 then
    v_rate := v_term.piece_rate;

  elsif v_assign_rate is not null then
    v_rate := v_assign_rate;

  else
    /* توافق قديم: نداء من غير p_assignment بيرجع لآخر تعيين للصنايعي
       على نفس المرحلة، زي 0045. */
    select wa.rate into v_rate
      from public.work_assignments wa
     where wa.employee_id = p_employee
       and wa.stage_code = p_stage
     order by wa.assigned_at desc
     limit 1;
  end if;

  return public.fn_money(coalesce(p_accepted, 0) * coalesce(v_rate, 0));
end;
$$;

comment on function public.fn_receipt_amount(uuid, text, integer, date, uuid) is
  'أجر القطعة للسطر: استثناء السعر على التعيين لو موجود، وإلا شرط أجر القطعة، '
  'وإلا سعر الخطة. الصنايعي الثابت بيرجع صفر لأن قبضه من تشغيل الرواتب.';

revoke all on function public.fn_receipt_amount(uuid, text, integer, date, uuid)
  from public, anon, authenticated;
grant execute on function public.fn_receipt_amount(uuid, text, integer, date, uuid)
  to service_role;

-- ----------------------------------------------------------------------------
-- 3. rpc_receive_work: يمرّر رقم التعيين عشان fn_receipt_amount تشوف الاستثناء
--
-- نسخة 0081 حرفيًا مع تغيير واحد: بنمرّر v_assign.id بدل ما نسيب الدالة
-- تدوّر على آخر تعيين. الباقي زي ما هو.
-- ----------------------------------------------------------------------------
create or replace function public.rpc_receive_work(
  p_assignment uuid,
  p_accepted   integer,
  p_rejected   integer,
  p_rework     integer,
  p_date       date default null,
  p_reject_reasons jsonb default '[]'::jsonb,
  p_key        text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_sub    public.work_submissions;
  v_row    public.work_receipts;
  v_total  integer;
  v_amount numeric;
  v_r      jsonb;
  v_mine   boolean;
begin
  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;

  v_mine := exists (
    select 1 from public.profiles p
     where p.id = auth.uid() and p.employee_id = v_assign.employee_id
  );

  if v_mine then
    perform public.fn_raise('E_FORBIDDEN',
      'you cannot approve your own work — submit it with rpc_submit_work');
  end if;

  perform public.fn_require('production.receive');

  if v_assign.status not in ('open', 'submitted') then
    perform public.fn_raise('E_INVALID',
      case v_assign.status
        when 'received'  then 'this assignment was already approved'
        when 'cancelled' then 'this assignment was cancelled'
        else 'this assignment is ' || v_assign.status
      end);
  end if;

  if v_assign.status = 'submitted' then
    select * into v_sub from public.work_submissions where assignment_id = p_assignment;
    if not found then
      perform public.fn_raise('E_INVALID',
        'assignment is marked submitted but no submission record exists');
    end if;
  end if;

  if coalesce(p_accepted, 0) < 0
     or coalesce(p_rejected, 0) < 0
     or coalesce(p_rework, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'quantities cannot be negative');
  end if;

  v_total := coalesce(p_accepted, 0) + coalesce(p_rejected, 0) + coalesce(p_rework, 0);
  if v_total <> v_assign.quantity then
    perform public.fn_raise('E_QUANTITY_MISMATCH',
      'accepted + rejected + rework must equal ' || v_assign.quantity);
  end if;

  if coalesce(p_rejected, 0) > 0
     and jsonb_array_length(coalesce(p_reject_reasons, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'pick a reject reason');
  end if;

  /* الأجر بيتحسب هنا بس — أول لحظة الشغل بقت مستحق. بنمرّر التعيين نفسه
     عشان استثناء السعر (rate_override) يبان. */
  v_amount := public.fn_receipt_amount(
    v_assign.employee_id, v_assign.stage_code, coalesce(p_accepted, 0),
    coalesce(p_date, current_date), v_assign.id);

  insert into public.work_receipts
    (assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
  values
    (p_assignment, coalesce(p_accepted, 0), coalesce(p_rejected, 0),
     coalesce(p_rework, 0), v_amount, coalesce(p_date, current_date), auth.uid())
  returning * into v_row;

  for v_r in select * from jsonb_array_elements(coalesce(p_reject_reasons, '[]'::jsonb))
  loop
    if coalesce((v_r ->> 'qty')::integer, 0) > 0 then
      insert into public.work_receipt_rejects (receipt_id, reason_code, qty)
      values (v_row.id, v_r ->> 'reason_code', (v_r ->> 'qty')::integer)
      on conflict (receipt_id, reason_code)
        do update set qty = public.work_receipt_rejects.qty + excluded.qty;
    end if;
  end loop;

  if v_sub.id is not null then
    delete from public.work_submissions where id = v_sub.id;
  end if;

  update public.work_assignments set status = 'received' where id = p_assignment;

  perform public.fn_audit('receive', 'work_receipts', v_row.id::text, null, to_jsonb(v_row));
  return jsonb_build_object('id', v_row.id, 'amount', v_amount, 'bonus', 0,
                            'submitted_by_worker', v_sub.id is not null);
end;
$$;

revoke all on function public.rpc_receive_work(uuid, integer, integer, integer, date, jsonb, text)
  from public, anon;
grant execute on function public.rpc_receive_work(uuid, integer, integer, integer, date, jsonb, text)
  to authenticated;

-- ----------------------------------------------------------------------------
-- 4. rpc_assign_bundle: p_rate اختياري — استثناء السعر على التعيين ده
--
-- نسخة 0094 حرفيًا مع p_rate. القاعدة: السعر المبعوت يعتبر استثناءً فقط
-- لما يختلف عن سعر خطة الأمر؛ لو نفس السعر أو null يبقى استكمال عادي
-- (rate_override = false) عشان شرط أجر الصنايعي يفضل شغّال زي قبل كده.
-- ----------------------------------------------------------------------------
drop function if exists public.rpc_assign_bundle(text, text, uuid, text);

create or replace function public.rpc_assign_bundle(
  p_code     text,
  p_stage    text,
  p_employee uuid,
  p_key      text default null,
  p_rate     numeric default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_bundle      public.bundles;
  v_order       public.production_orders;
  v_plan_rate   numeric;
  v_row         public.work_assignments;
  v_hash        text;
  v_prev        jsonb;
  v_done        integer;
  v_remaining   integer;
  v_rate        numeric;
  v_override    boolean;
begin
  perform public.fn_require('production.assignment.create');

  v_hash := md5(coalesce(p_code, '') || '|' || coalesce(p_stage, '')
                || '|' || coalesce(p_employee::text, '')
                || '|' || coalesce(p_rate::text, ''));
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

  select rate into v_plan_rate from public.production_order_stages
   where order_id = v_bundle.order_id and stage_code = p_stage;
  if v_plan_rate is null then
    perform public.fn_raise('E_INVALID', 'this stage is not part of the order plan');
  end if;

  if p_rate is not null and p_rate < 0 then
    perform public.fn_raise('E_INVALID', 'the stage price cannot be negative');
  end if;

  v_rate := coalesce(p_rate, v_plan_rate);
  /* استثناء صريح = سعر مختلف عن الخطة. نفس السعر أو null استكمال عادي. */
  v_override := (p_rate is not null and p_rate <> v_plan_rate);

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
    (bundle_id, stage_code, employee_id, quantity, rate, rate_override, created_by)
  values
    (v_bundle.id, p_stage, p_employee, v_remaining, v_rate, v_override, auth.uid())
  returning * into v_row;

  update public.bundles set status = 'in_progress' where id = v_bundle.id;

  perform public.fn_audit('assign', 'work_assignments', v_row.id::text, null, to_jsonb(v_row));

  if p_key is not null then
    perform public.fn_remember('rpc_assign_bundle', p_key, v_hash, to_jsonb(v_row));
  end if;

  return to_jsonb(v_row);
end;
$$;

revoke all on function public.rpc_assign_bundle(text, text, uuid, text, numeric) from public;
grant execute on function public.rpc_assign_bundle(text, text, uuid, text, numeric)
  to authenticated, service_role;

commit;
