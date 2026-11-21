-- Bundle split: cut one bundle into two, moving the operational codes with it.
-- Splitting is only legal while the bundle is still in the factory and no piece
-- has left for a worker, so a split can never orphan an open assignment.

-- A split is a one-shot user action, so the key lives on the row it creates.
alter table public.bundles add column if not exists split_key text unique;

create or replace function public.rpc_split_bundle(
  p_bundle uuid, p_quantity numeric, p_key text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_qty numeric; v_status text; v_order uuid; v_cut uuid;
  v_size text; v_colour text; v_label text; v_date date;
  v_code text; v_new uuid; v_moved int := 0; v_row record;
begin
  perform public.fn_require_permission('production.bundle.create');

  select quantity, status, order_id, cut_line_id, size, colour, colour_label, cut_date
    into v_qty, v_status, v_order, v_cut, v_size, v_colour, v_label, v_date
    from public.bundles where id = p_bundle;
  if v_qty is null then perform public.fn_raise('E_BUNDLE_NOT_FOUND'); end if;
  if v_status = 'cancelled' then perform public.fn_raise('E_BUNDLE_CANCELLED'); end if;
  if v_status = 'delivered' then perform public.fn_raise('E_BUNDLE_DELIVERED'); end if;

  if p_quantity is null or p_quantity <= 0 or p_quantity >= v_qty then
    perform public.fn_raise('E_SPLIT_QUANTITY', v_qty::text);
  end if;
  if p_quantity <> floor(p_quantity) then perform public.fn_raise('E_WHOLE_PIECES'); end if;

  if exists (select 1 from public.work_assignments
              where bundle_id = p_bundle and received_at is null) then
    perform public.fn_raise('E_BUNDLE_IN_FLIGHT');
  end if;

  if p_key is not null and exists (
       select 1 from public.bundles where split_key = p_key) then
    return jsonb_build_object('replayed', true);
  end if;

  v_code := public.fn_next_code('BND');
  insert into public.bundles (code, barcode, order_id, cut_line_id, size, colour,
                              colour_label, quantity, cut_date, split_key)
  values (v_code, 'GF' || v_code, v_order, v_cut, v_size, v_colour, v_label,
          p_quantity, v_date, p_key)
  returning id into v_new;

  -- Operational codes move highest-serial-first so the original bundle keeps the
  -- low numbers, which is what a printed label sheet already in the factory says.
  for v_row in
    select code from public.operational_codes
     where bundle_id = p_bundle order by serial desc limit p_quantity::int
  loop
    update public.operational_codes set bundle_id = v_new where code = v_row.code;
    v_moved := v_moved + 1;
  end loop;

  if v_moved <> p_quantity then
    perform public.fn_raise('E_SPLIT_CODES', v_moved::text || ' / ' || p_quantity::text);
  end if;

  update public.bundles set quantity = v_qty - p_quantity where id = p_bundle;

  return jsonb_build_object('bundle', v_code, 'quantity', p_quantity,
                            'remaining', v_qty - p_quantity, 'codes_moved', v_moved,
                            'replayed', false);
end $$;

grant execute on function public.rpc_split_bundle(uuid, numeric, text) to authenticated;

-- The bundles tab needs the stage label, not just the code.
create or replace view public.v_bundles as
  select b.id, b.code, b.barcode, b.order_id, o.code as order_code, o.model_name,
         c.name as customer_name, b.size, b.colour,
         nullif(coalesce(b.colour_label, b.colour), '') as colour_label,
         (b.colour <> '') as has_colour,
         b.quantity, b.status, b.cut_date,
         public.fn_size_rank(b.size) as size_rank,
         b.created_at,
         (select count(*) from public.operational_codes oc where oc.bundle_id = b.id) as code_count,
         (select min(oc.code) from public.operational_codes oc where oc.bundle_id = b.id) as first_code,
         (select max(oc.code) from public.operational_codes oc where oc.bundle_id = b.id) as last_code,
         (select wa.stage_code from public.work_assignments wa
           where wa.bundle_id = b.id and wa.received_at is null limit 1) as current_stage,
         (select e.name from public.work_assignments wa
            join public.employees e on e.id = wa.employee_id
           where wa.bundle_id = b.id and wa.received_at is null limit 1) as current_holder,
         -- Appended last: CREATE OR REPLACE VIEW may only add columns at the end.
         (select s.name_ar from public.work_assignments wa
            join public.production_order_stages s
              on s.order_id = wa.order_id and s.code = wa.stage_code
           where wa.bundle_id = b.id and wa.received_at is null limit 1) as current_stage_name
    from public.bundles b
    join public.production_orders o on o.id = b.order_id
    join public.customers c on c.id = o.customer_id;

grant select on public.v_bundles to authenticated;
