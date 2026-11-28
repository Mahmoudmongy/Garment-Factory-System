-- ============================================================================
-- 0089 — rpc_assign_bundle يسند الكمية المتبقية مش الكمية كلها
--
-- rpc_assign_bundle كان بيسند v_bundle.quantity دايمًا، حتى لو المرحلة
-- اتسلّم منها جزء قبل كده. مثال حقيقي: شنطة ١٢٠، التعريش اتسلّم ١١٨ واترفض
-- ٢، فالمتبقي ٢. النداء التالي كان بيسند ١٢٠ تاني — يعني ٢٤٠ مسندة على شنطة
-- ١٢٠، والشاشة بتجمع الـaccepted فبتطلع ٢٣٨ قطعة لشنطة واحدة.
--
-- الفحص القديم كان بيمنع التعيين المزدوج وقت ما يكون فيه تعيين مفتوح
-- ('open'/'submitted') بس. أول ما التعيين يتقفل، الشنطة ترجع تقبل كمية كاملة
-- كأن المرحلة ما اتلمستش.
--
-- الحل: quantity = المتبقي = b.quantity - المقبول. المرفوض ما بيتحسبش منجز
-- لأنه بيرجع كـrework، فلو حسبناه منجز كان ضاع من الشغل. ده نفس حساب
-- stage_done في v_ui_bundle_queue، فالشاشة والدالة بيقروا نفس الحقيقة.
--
-- لو المتبقي صفر، المرحلة خلصت: نرفض التعيين برسالة واضحة بدل ما نعمل صف
-- بكمية صفر.
-- ============================================================================

begin;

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

  /* المقبول بس هو اللي بيقفل المرحلة — نفس حساب stage_done في
     v_ui_bundle_queue. المرفوض مش بيتحسب منجز: بيرجع للصنايعي تاني كـrework،
     فلازم يفضل متبقي ويتسند. لو حسبناه منجز، الـ٢ قطع المرفوضة في مثال
     الشنطة ١٢٠ كانت هتختفي من الشغل ومحدش هيعملها. */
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

commit;
