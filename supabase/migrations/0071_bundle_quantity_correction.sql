-- 0071 — تصحيح عدد القطع في شنطة بعد القص.
--
-- القص على الأرض مش بيدّي الرقم المكتوب في الورقة: المتر بيطلع أقل، أو القصّار
-- بيقصّ قطعة زيادة، أو العدد بيتحسب غلط. قبل الهجرة دي كان الحل الوحيد إن
-- المستخدم يقسم الشنطة — وده بيزوّد عدد الشنط والأكواد على الفاضي — أو يلغي
-- الأمر ويعمل قص جديد، وده بيمسح الشغل اللي اتسلّم.
--
-- rpc_adjust_bundle_quantity بتعدّل العدد في مكانه. الحدود:
--   * الشنطة الملغية مالهاش عدد يتعدّل.
--   * العدد الجديد لازم يكون أكبر من صفر.
--   * مجموع الشنط على مستوى الأمر ما يعديش كمية الأمر (production_orders.quantity)،
--     لأن ده هو الرقم اللي العميل دفعه؛ الزيادة عليه بتخلي cut_percent > 100%
--     وبتخلي التسليم يطلب بضاعة مش موجودة.
--   * الشغل المسلَّم أو المستلم على الشنطة بيقفل التعديل، لأن work_receipts.amount
--     اتحسب على العدد القديم — تعديله بعد كده بيخلق فرق أجر مش متسجل في أي مكان.
--
-- التصحيح مسجّل في audit_log بنوع bundle_adjust، وفيه العدد قبل وبعد.

create or replace function public.rpc_adjust_bundle_quantity(
  p_bundle   uuid,
  p_quantity integer,
  p_reason   text default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_bnd    public.bundles;
  v_order  public.production_orders;
  v_other  integer;
  v_reason text;
begin
  perform public.fn_require('production.cutting.execute');

  select * into v_bnd from public.bundles where id = p_bundle;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'bundle not found');
  end if;
  if v_bnd.status = 'cancelled' then
    perform public.fn_raise('E_INVALID', 'الشنطة ملغية — مفيش عدد يتعدّل');
  end if;

  if coalesce(p_quantity, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'عدد القطع لازم يكون أكبر من صفر');
  end if;

  if p_quantity = v_bnd.quantity then
    return jsonb_build_object('bundle', v_bnd.op_code, 'quantity', v_bnd.quantity,
                              'changed', false);
  end if;

  select * into v_order from public.production_orders where id = v_bnd.order_id;

  /* العمل المسلَّم أو المستلم بيقفل التعديل: الأجر اتحسب على العدد القديم. */
  if exists (
    select 1
      from public.work_assignments wa
      left join public.work_receipts wr on wr.assignment_id = wa.id
     where wa.bundle_id = p_bundle
       and (wa.status <> 'cancelled' or wr.id is not null)
  ) then
    perform public.fn_raise('E_BUNDLE_HAS_WORK',
      'الشنطة عليها شغل مسلَّم أو مستلم — مينفعش عددها يتعدّل');
  end if;

  /* الباقي من الأمر بعد استبعاد الشنطة نفسها. الزيادة مسموحة لحد الكمية
     المتفق عليها مع العميل. */
  select coalesce(sum(quantity), 0)::integer into v_other
    from public.bundles
   where order_id = v_bnd.order_id
     and id <> p_bundle
     and status <> 'cancelled';

  if v_other + p_quantity > v_order.quantity then
    perform public.fn_raise('E_OVER_ORDER_QUANTITY',
      'مجموع الشنط هيبقى ' || (v_other + p_quantity)
      || ' والكمية المتفق عليها ' || v_order.quantity);
  end if;

  v_reason := nullif(btrim(coalesce(p_reason, '')), '');

  update public.bundles
     set quantity = p_quantity, updated_at = now()
   where id = p_bundle;

  perform public.fn_audit('bundle_adjust', 'bundles', p_bundle::text, null,
    jsonb_build_object('code', v_bnd.op_code, 'from', v_bnd.quantity,
                       'to', p_quantity, 'reason', v_reason,
                       'order', v_order.code));

  return jsonb_build_object('bundle', v_bnd.op_code, 'from', v_bnd.quantity,
                            'to', p_quantity, 'changed', true,
                            'order_quantity', v_order.quantity,
                            'cut_after', v_other + p_quantity);
end;
$$;

revoke all on function public.rpc_adjust_bundle_quantity(uuid, integer, text, text)
  from public, anon;
grant execute on function public.rpc_adjust_bundle_quantity(uuid, integer, text, text)
  to authenticated, service_role;
