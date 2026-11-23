-- ============================================================================
-- 0019 — تعديل المستندات بعد ترحيلها.
-- في الواقع بيحصل إن أمر يتكتب 60 قطعة وبعدين يتضح إنه 61، أو استلام قماش
-- يتسجل برقم ويتصحح بعد كده. الدوال دي بتسمح بالتعديل طول ما المستند مفتوح،
-- وبتسجل كل تغيير في سجل التعديلات عن طريق الـ triggers الموجودة.
--
-- الكمية مسموح تنزل تحت اللي اتقص فعلاً: القصة نفسها ممكن تكون اتسجلت غلط.
-- اللي مش مسموح إن المستند المُلغي أو المقفول يتعدل — ده بيبوّظ حسابات مقفولة.
-- ============================================================================

-- ------------------------------------------------------------------ أمر تشغيل
create or replace function public.rpc_update_order(
  p_id uuid,
  p_quantity numeric default null,
  p_piece_price numeric default null,
  p_model text default null,
  p_due_date date default null,
  p_order_date date default null,
  p_notes text default null,
  p_customer uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_status text; v_old_qty numeric; v_new_qty numeric;
begin
  perform public.fn_require_permission('production.order.edit');

  select status, quantity into v_status, v_old_qty
    from public.production_orders where id = p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND'); end if;
  if v_status <> 'open' then perform public.fn_raise('E_ORDER_NOT_OPEN', v_status); end if;

  if p_quantity is not null and p_quantity <= 0 then
    perform public.fn_raise('E_QTY_POSITIVE');
  end if;
  if p_piece_price is not null and p_piece_price < 0 then
    perform public.fn_raise('E_PRICE_NEGATIVE');
  end if;

  v_new_qty := coalesce(p_quantity, v_old_qty);

  update public.production_orders
     set quantity    = v_new_qty,
         piece_price = coalesce(p_piece_price, piece_price),
         model_name  = coalesce(nullif(trim(p_model), ''), model_name),
         due_date    = coalesce(p_due_date, due_date),
         order_date  = coalesce(p_order_date, order_date),
         notes       = coalesce(p_notes, notes),
         customer_id = coalesce(p_customer, customer_id)
   where id = p_id;

  return jsonb_build_object('id', p_id, 'quantity', v_new_qty,
                            'old_quantity', v_old_qty);
end $$;

-- ------------------------------------------------------------ استلام قماش
create or replace function public.rpc_update_fabric_receipt(
  p_id uuid,
  p_quantity numeric default null,
  p_colour text default null,
  p_date date default null,
  p_notes text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_row public.customer_fabric_movements;
begin
  perform public.fn_require_permission('production.fabric.receive');

  select * into v_row from public.customer_fabric_movements where id = p_id;
  if not found then perform public.fn_raise('E_NOT_FOUND'); end if;
  if v_row.movement <> 'receive' then perform public.fn_raise('E_NOT_A_RECEIPT'); end if;
  if p_quantity is not null and p_quantity <= 0 then
    perform public.fn_raise('E_QTY_POSITIVE');
  end if;
  if p_colour is not null and trim(p_colour) = '' then
    perform public.fn_raise('E_COLOUR_REQUIRED');
  end if;

  update public.customer_fabric_movements
     set quantity  = coalesce(p_quantity, quantity),
         colour    = coalesce(nullif(trim(p_colour), ''), colour),
         txn_date  = coalesce(p_date, txn_date),
         notes     = coalesce(p_notes, notes)
   where id = p_id;

  return jsonb_build_object('id', p_id);
end $$;

grant execute on function public.rpc_update_order(uuid, numeric, numeric, text, date, date, text, uuid) to authenticated;
grant execute on function public.rpc_update_fabric_receipt(uuid, numeric, text, date, text) to authenticated;
