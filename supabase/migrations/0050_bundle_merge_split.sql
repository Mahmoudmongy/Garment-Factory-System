/* ============================================================================
   دمج وتقسيم الشنط — الشنطة هي وحدة الشغل، فلازم تتقفل وتتقسم بأمان.

   الدمج: أتنين أو أكتر من نفس اللون والمقاس (أو الاتنين فاضيين، يعني قص
   بالمقاسات بس) ومالهمش أي شغل مسلَّم. الكمية بتتجمع، والشنط المدموجة
   بتتقفل بحالة cancelled مرفوضة، والكود التشغيلي الجديد بياخده أول شنطة
   (الأقدم) عن طريق unique على op_code. سبب الإلغاء بيتسجل عشان التايم لاين.

   التقسيم: الشنطة الأصلية بتفضل بكودها وكميتها بتقل، والجزء اللي بيتقسم
   بياخد كود تشغيلي جديد بنفس اللون والمقاس. مفيش نقل لشغل مسلَّم لأن
   التقسيم ممنوع أصلاً على شنطة فيها شغل.
   ========================================================================== */

-- -----------------------------------------------------------------------------
-- A merged bundle is retired, not deleted: its code stays on labels already
-- printed and stuck to the bundle, so the row has to survive to be traced.
-- -----------------------------------------------------------------------------
alter table public.bundles drop constraint if exists bundles_status_check;
alter table public.bundles add constraint bundles_status_check
  check (status in ('open', 'in_progress', 'done', 'held', 'cancelled'));

-- -----------------------------------------------------------------------------
-- rpc_merge_bundles(p_bundles uuid[], p_key text)
--   Merges bundles that share colour + size and have no work assigned.
--   The surviving bundle is the earliest one; it keeps its operational code
--   because that code is already printed on the labels sitting on the bundle.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_merge_bundles(
  p_bundles uuid[],
  p_key     text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_ids     uuid[] := '{}';
  v_target  public.bundles;
  v_b       public.bundles;
  v_qty     integer := 0;
  v_colour  text;
  v_size    text;
  v_order   uuid;
  v_id      uuid;
begin
  perform public.fn_require('production.cutting.execute');

  -- Deduplicate first: a double-clicked checkbox must not double the quantity.
  select array_agg(distinct x) into v_ids from unnest(p_bundles) x;
  if coalesce(array_length(v_ids, 1), 0) < 2 then
    perform public.fn_raise('E_INVALID', 'اختر شنطتين على الأقل للدمج');
  end if;

  select * into v_target from public.bundles where id = v_ids[1];
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'bundle not found');
  end if;
  v_order  := v_target.order_id;
  v_colour := v_target.color;
  v_size   := v_target.size;

  foreach v_id in array v_ids
  loop
    select * into v_b from public.bundles where id = v_id;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'bundle not found');
    end if;
    if v_b.order_id <> v_order then
      perform public.fn_raise('E_INVALID', 'الشنط من أوامر مختلفة');
    end if;
    if v_b.status = 'cancelled' then
      perform public.fn_raise('E_INVALID', 'الشنطة ' || v_b.op_code || ' ملغية');
    end if;
    if v_b.color is distinct from v_colour or v_b.size is distinct from v_size then
      perform public.fn_raise('E_INVALID',
        'الدمج لشنط نفس اللون والمقاس بس — ' || v_b.op_code || ' مختلف');
    end if;
    if exists (select 1 from public.work_assignments wa
                where wa.bundle_id = v_id and wa.status <> 'cancelled') then
      perform public.fn_raise('E_INVALID',
        'الشنطة ' || v_b.op_code || ' عليها شغل مسلَّم — مينفعش تتدمج');
    end if;

    if v_b.created_at < v_target.created_at then
      v_target := v_b;
    end if;
    v_qty := v_qty + v_b.quantity;
  end loop;

  -- Close the absorbed bundles. Their codes stay unique rows for the audit trail,
  -- so a printed label can still be traced back to what it belonged to.
  foreach v_id in array v_ids
  loop
    if v_id <> v_target.id then
      update public.bundles
         set status = 'cancelled', updated_at = now()
       where id = v_id;
    end if;
  end loop;

  update public.bundles
     set quantity = v_qty, updated_at = now()
   where id = v_target.id
   returning * into v_target;

  perform public.fn_audit('merge_bundles', 'bundles', v_target.id::text, null,
    jsonb_build_object('into', v_target.op_code, 'merged', to_jsonb(v_ids),
                       'quantity', v_qty));

  return jsonb_build_object('bundle', v_target.op_code, 'id', v_target.id,
                            'quantity', v_qty, 'merged', to_jsonb(v_ids));
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_split_bundle(p_bundle uuid, p_quantity integer, p_key text)
--   Takes p_quantity pieces out into a new bundle with a fresh operational code.
--   Only bundles with no assigned work can be split: moving an in-flight stage
--   between bundles would silently move someone's wages.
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
  v_src   public.bundles;
  v_bnd   public.bundles;
  v_code  text;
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

  v_code := public.fn_next_code('BND');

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

grant execute on function public.rpc_merge_bundles(uuid[], text) to authenticated;
grant execute on function public.rpc_split_bundle(uuid, integer, text) to authenticated;
