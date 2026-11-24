/* ============================================================================
   القص بقى مرحلة ليها استلام، فاللي بعدها ما يفتحش غير لما تتسلم.

   المشكلة: rpc_execute_cutting كانت بتعمل الشنط وبس. مرحلة «القص» عمرها ما
   بتاخد work_receipt، و v_ui_bundle_queue بتحسب جاهزية المرحلة من مجموع
   المقبول في work_receipts. فالقص كانت false للأبد، وأي مرحلة
   depends_on = {cut} كانت مقفولة للأبد — الصنايعي يشوف طابور فاضي بعد القص
   حتى لو صنعته مظبوطة. ده اللي كان بيوقف الإنتاج في الإنتاج الحقيقي.

   السلوك الجديد:
   • اللي بينفّذ القص وله كارت موظف → القص يتسجل استلام باسمه وبسعر المرحلة
     في الأمر ده، وأي مرحلة بعدها تفتح فورًا.
   • اللي بينفّذ القص وما لوش كارت موظف (زي المدير) → الشنط بتتعمل عادي،
     والقص يفضل «متاح» في طابور الصنايعية. القصاص اللي صنعته فيها cut بيشوفه،
     يستلمه، ويسلّمه — وبعدها تفتح المرحلة اللي بعده.

   يعني القص ما بيتخطاش أبدًا: إما بيتسجل لحظة تنفيذه، أو يستنّى قصاص.
   ========================================================================== */

create or replace function public.rpc_execute_cutting(
  p_order   uuid,
  p_bundles jsonb,
  p_date    date default null,
  p_key     text default null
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

    insert into public.bundles (order_id, op_code, quantity, color, size, created_by)
    values (p_order, v_code, (v_b ->> 'quantity')::integer,
            nullif(btrim(coalesce(v_b ->> 'color', '')), ''),
            v_size,
            auth.uid())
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
                          jsonb_build_object('bundles', v_seq, 'pieces', v_total));
  return jsonb_build_object('bundles', v_seq, 'pieces', v_total,
                            'bundle_ids', to_jsonb(v_ids));
end;
$$;
