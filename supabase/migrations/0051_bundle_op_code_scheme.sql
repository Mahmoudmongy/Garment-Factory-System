/* ============================================================================
   الكود التشغيلي للشنطة: <حرف العميل><المقاس><المسلسل> — مثال MM0001.

   المرجع بيطبع الكود ده على الليبل وعلى إذن القص، والصنايعي بيقراه في الإذن
   اللي في إيده. الحرف بيفرّق العميل، والمقاس بيفرّق الشنطة، والمسلسل بيمنع
   التكرار. أربع خانات في المسلسل زي المرجع بالظبط.

   حرف العميل موجود في customers.op_letter من أول يوم، بس القص القديم كان
   بيولّد <كود الأمر>-<رقم> ومكانش بيستخدمه. الهجرة دي بتوصّله.

   لو العميل مش متسجّل عليه حرف، أو الشنطة من غير مقاس، البادئة بتطلع ناقصة
   (مثلاً 'M0001' أو 'L0001') وده مقبول. لو الاتنين ناقصين بنرجع لـBND عشان
   الكود ما يبقاش أرقام لوحده.
   ========================================================================== */

create or replace function public.fn_bundle_code(p_order uuid, p_size text)
returns text
language plpgsql
as $$
declare
  v_letter text;
  v_prefix text;
begin
  select upper(btrim(coalesce(c.op_letter, '')))
    into v_letter
    from public.production_orders o
    left join public.customers c on c.id = o.customer_id
   where o.id = p_order;

  v_prefix := coalesce(v_letter, '') || upper(btrim(coalesce(p_size, '')));
  if v_prefix = '' then
    v_prefix := 'BND';
  end if;

  return public.fn_next_code(v_prefix, 4);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_execute_cutting: same signature and same behaviour, except the generated
-- code. An explicitly passed code still wins, so a caller that already has its
-- own numbering is not overridden.
-- -----------------------------------------------------------------------------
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
  v_order  public.production_orders;
  v_b      jsonb;
  v_seq    integer := 0;
  v_code   text;
  v_size   text;
  v_ids    uuid[] := '{}';
  v_total  integer := 0;
  v_new_id uuid;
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

    v_total := v_total + (v_b ->> 'quantity')::integer;
  end loop;

  perform public.fn_audit('cut', 'production_orders', p_order::text, null,
                          jsonb_build_object('bundles', v_seq, 'pieces', v_total));
  return jsonb_build_object('bundles', v_seq, 'pieces', v_total, 'bundle_ids', to_jsonb(v_ids));
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_split_bundle: the new half takes a code from the same scheme as its
-- source, so the two halves of one physical bundle stay visually related.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_split_bundle(
  p_bundle   uuid,
  p_quantity integer,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_src  public.bundles;
  v_bnd  public.bundles;
  v_code text;
begin
  perform public.fn_require('production.cutting.execute');

  select * into v_src from public.bundles where id = p_bundle;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'bundle not found');
  end if;
  if v_src.status = 'cancelled' then
    perform public.fn_raise('E_INVALID', 'الشنطة ملغية');
  end if;
  if coalesce(p_quantity, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'عدد القطع لازم يكون أكبر من صفر');
  end if;
  if p_quantity >= v_src.quantity then
    perform public.fn_raise('E_INVALID',
      'لازم تسيب قطعة واحدة على الأقل في ' || v_src.op_code);
  end if;
  if exists (select 1 from public.work_assignments wa
              where wa.bundle_id = p_bundle and wa.status <> 'cancelled') then
    perform public.fn_raise('E_INVALID',
      'الشنطة عليها شغل مسلَّم — مينفعش تتقسم');
  end if;

  v_code := public.fn_bundle_code(v_src.order_id, v_src.size);

  insert into public.bundles (order_id, op_code, quantity, color, size, created_by)
  values (v_src.order_id, v_code, p_quantity, v_src.color, v_src.size, auth.uid())
  returning * into v_bnd;

  update public.bundles
     set quantity = quantity - p_quantity, updated_at = now()
   where id = p_bundle;

  perform public.fn_audit('split_bundle', 'bundles', p_bundle::text, null,
    jsonb_build_object('into', v_code, 'quantity', p_quantity,
                       'left', v_src.quantity - p_quantity));

  return jsonb_build_object('bundle', v_code, 'id', v_bnd.id, 'quantity', p_quantity);
end;
$$;

grant execute on function public.fn_bundle_code(uuid, text) to authenticated;
