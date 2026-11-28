-- ============================================================================
-- 0088 — rpc_assign_bundle نسخة واحدة بس
--
-- 0012 خلقت rpc_assign_bundle(text, text, uuid, text) — المعامل الرابع p_key
-- اختياري، فالتوقيع الفعلي ٤ معاملات.
-- 0082 أعادت تعريف الدالة بـ٣ معاملات (من غير p_key) عشان تمنع التعيين
-- المزدوج. الـcreate or replace ما استبدلش القديمة: غيّر قائمة المعاملات،
-- فبقيت دالتين بنفس الاسم. من ساعتها أي نداء بـ٣ معاملات بيرجع
--
--     function public.rpc_assign_bundle(p_code => text, p_stage => text,
--     p_employee => uuid) is not unique
--
-- يعني تسليم الشنطة من شاشة رئيس العمال ومن شاشة الأمر — الاتنين بيقفوا،
-- والشغل عمره ما بيتوزّع.
--
-- الحل: نحذف النسخة القديمة (٤ معاملات) ونسيب نسخة 0082 اللي فيها فحص
-- 'submitted'، ونرجّع p_key اختياري للنسخة الباقية.
-- ============================================================================

begin;

/* لازم الاتنين يتشالوا. لو سيبنا أي واحدة، النداء بـ٣ معاملات يفضل ملتبس
   لأن الـp_key له قيمة افتراضية، فالاتنين بيقبلوا ٣ معاملات. */
drop function if exists public.rpc_assign_bundle(text, text, uuid, text);
drop function if exists public.rpc_assign_bundle(text, text, uuid);

/* النسخة الباقية كانت ٣ معاملات. بنعيد تعريفها بـp_key اختياري عشان إعادة
   الإرسال من الشبكة ما تعملش تعيين تاني. النداء بـ٣ معاملات يفضل شغّال
   لأن المعامل له قيمة افتراضية. */
create or replace function public.rpc_assign_bundle(
  p_code     text,
  p_stage    text,
  p_employee uuid,
  p_key      text default null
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
  v_hash   text;
  v_prev   jsonb;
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

  if p_key is not null then
    perform public.fn_remember('rpc_assign_bundle', p_key, v_hash, to_jsonb(v_row));
  end if;

  return to_jsonb(v_row);
end;
$$;

revoke all on function public.rpc_assign_bundle(text, text, uuid, text) from public, anon;
grant execute on function public.rpc_assign_bundle(text, text, uuid, text)
  to authenticated, service_role;

commit;
