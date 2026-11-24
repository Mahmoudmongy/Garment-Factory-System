/* ============================================================================
   القص ما يعدّيش كمية الأمر.

   لما كود الشنطة كان <كود الأمر>-<رقم مسلسل>، أي قص تاني كان بيخبط في unique
   على نفس الكود فيترفض بـ23505. ده كان بيرفض العملية، بس بسبب غلط: الرسالة
   كانت «البيان مكرر» بدل «الكمية أكبر من الأمر». والكارثة إن الرقم المسلسل
   بقى بيتولّد في الهجرة 0051، فالتصادم راح والقص الزائد بقى يعدّي بصمت.

   الاختبار في 003 كان بيثبّت السلوك الغلط ده (throws_ok على 23505). الهجرة دي
   بتخلّي الرفض مقصود وواضح: مجموع الشنط بعد القص ما يعدّيش كمية الأمر.

   الشنط الملغية (من الدمج في 0050) مش بتتحسب، لأنها اتدمجت في شنطة تانية
   وكميتها محسوبة هناك مرة واحدة.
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
  v_order   public.production_orders;
  v_b       jsonb;
  v_seq     integer := 0;
  v_code    text;
  v_size    text;
  v_ids     uuid[] := '{}';
  v_total   integer := 0;
  v_cut     integer := 0;
  v_new_id  uuid;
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
  end loop;

  perform public.fn_audit('cut', 'production_orders', p_order::text, null,
                          jsonb_build_object('bundles', v_seq, 'pieces', v_total));
  return jsonb_build_object('bundles', v_seq, 'pieces', v_total,
                            'bundle_ids', to_jsonb(v_ids));
end;
$$;
