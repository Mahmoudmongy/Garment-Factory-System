-- Model photos on production orders.
--
-- This is an addition of ours, not parity with the reference app: the reference
-- has no image upload on /orders/new and none in the order detail screen. The
-- photo lets the foreman and the workers see the garment they are sewing.
--
-- Design mirrors `employee-documents` (0015 + 0030) on purpose:
--   * private bucket, so a link cannot be forwarded outside the factory
--   * the order stores the storage *path*, never a URL
--   * the screen asks for a short-lived signed URL when it renders
--
-- Path convention: order-models/<order code>/<timestamp>-<rand>.<ext>. The order
-- code leads so the storage policies can scope by the first path segment without
-- a join, the same trick employee documents use with the employee code.

-- -----------------------------------------------------------------------------
-- Column: the path only. A URL would go stale the moment the bucket changes.
-- -----------------------------------------------------------------------------
alter table public.production_orders
  add column if not exists model_image_path text;

comment on column public.production_orders.model_image_path is
  'Storage path inside the order-models bucket. Null means no photo. Never a URL.';

-- -----------------------------------------------------------------------------
-- Storage bucket and policies.
--   read   - anyone who can view production orders
--   write  - anyone who can create them (upload happens at creation)
--   update - anyone who can edit them (replace the photo)
--   delete - anyone who can edit them
-- A plain Postgres used by the local checks has no storage schema, so skip there.
-- -----------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    return;
  end if;

  insert into storage.buckets (id, name, public)
  values ('order-models', 'order-models', false)
  on conflict (id) do nothing;

  drop policy if exists order_models_read on storage.objects;
  create policy order_models_read on storage.objects
    for select to authenticated
    using (
      bucket_id = 'order-models'
      and public.has_permission('production.order.view')
    );

  drop policy if exists order_models_write on storage.objects;
  create policy order_models_write on storage.objects
    for insert to authenticated
    with check (
      bucket_id = 'order-models'
      and public.has_permission('production.order.create')
    );

  drop policy if exists order_models_update on storage.objects;
  create policy order_models_update on storage.objects
    for update to authenticated
    using (
      bucket_id = 'order-models'
      and public.has_permission('production.order.edit')
    );

  drop policy if exists order_models_delete on storage.objects;
  create policy order_models_delete on storage.objects
    for delete to authenticated
    using (
      bucket_id = 'order-models'
      and public.has_permission('production.order.edit')
    );
end $$;

-- -----------------------------------------------------------------------------
-- rpc_set_order_model_image(p_order, p_path)
--
-- Separate from rpc_update_production_order because the photo is uploaded after
-- the order exists: the storage path contains the order code, which the client
-- only knows once the order is created. Keeping it separate also means a failed
-- upload never blocks order creation.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_set_order_model_image(
  p_order uuid,
  p_path  text,
  p_key   text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('p_order', p_order, 'p_path', p_path));
  v_prev jsonb;
  v_old  public.production_orders;
  v_new  public.production_orders;
begin
  perform public.fn_require('production.order.edit');

  v_prev := public.fn_replay('rpc_set_order_model_image', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  select * into v_old from public.production_orders where id = p_order for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;

  update public.production_orders
     set model_image_path = nullif(btrim(coalesce(p_path, '')), ''),
         updated_by       = auth.uid(),
         updated_at       = now()
   where id = p_order
  returning * into v_new;

  perform public.fn_audit('update', 'production_orders', p_order::text,
                          to_jsonb(v_old), to_jsonb(v_new));
  perform public.fn_remember('rpc_set_order_model_image', p_key, v_hash, to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

revoke all on function public.rpc_set_order_model_image(uuid, text, text) from public, anon;
grant execute on function public.rpc_set_order_model_image(uuid, text, text) to authenticated;

-- -----------------------------------------------------------------------------
-- rpc_create_production_order - same contract, now also carries the photo path
-- so an order created with a photo in one call needs no follow-up.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_production_order(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(p);
  v_prev   jsonb;
  v_row    public.production_orders;
  v_qty    integer := coalesce((p ->> 'quantity')::integer, 0);
  v_price  numeric := public.fn_money(coalesce((p ->> 'unit_price')::numeric, 0));
  v_stage  jsonb;
  v_seq    integer := 0;
begin
  perform public.fn_require('production.order.create');

  v_prev := public.fn_replay('rpc_create_production_order', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if nullif(p ->> 'customer_id', '') is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if coalesce(btrim(p ->> 'model'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'write the model');
  end if;
  if v_price < 0 then
    perform public.fn_raise('E_INVALID', 'unit price cannot be negative');
  end if;
  if v_qty <= 0 then
    perform public.fn_raise('E_INVALID', 'write the ordered quantity');
  end if;

  insert into public.production_orders
    (code, customer_id, model, unit_price, quantity, order_date, due_date,
     notes, template_id, model_image_path, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PO', 4),
     (p ->> 'customer_id')::uuid,
     btrim(p ->> 'model'),
     v_price, v_qty,
     current_date,
     nullif(p ->> 'due_date', '')::date,
     nullif(btrim(coalesce(p ->> 'notes', '')), ''),
     nullif(p ->> 'template_id', '')::uuid,
     nullif(btrim(coalesce(p ->> 'model_image_path', '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_row;

  for v_stage in select * from jsonb_array_elements(coalesce(p -> 'stages', '[]'::jsonb))
  loop
    v_seq := v_seq + 1;
    insert into public.production_order_stages
      (order_id, seq, stage_code, name_ar, rate, depends_on, due_date)
    values
      (v_row.id, v_seq,
       v_stage ->> 'stage_code',
       coalesce(nullif(btrim(coalesce(v_stage ->> 'name_ar', '')), ''), v_stage ->> 'stage_code'),
       public.fn_money(coalesce((v_stage ->> 'rate')::numeric, 0)),
       coalesce(
         (select array_agg(value)
            from jsonb_array_elements_text(coalesce(v_stage -> 'depends_on', '[]'::jsonb)) as value),
         '{}'::text[]),
       nullif(v_stage ->> 'due_date', '')::date);
  end loop;

  perform public.fn_audit('insert', 'production_orders', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_production_order', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- v_ui_orders - expose the path so the detail screen can render the photo.
-- Rebuilt from the 0026 definition, which superseded 0018 (it added closed_at
-- and ready_quantity). A view cannot gain a column in place, so it is dropped
-- and recreated with model_image_path added; everything else is byte-for-byte
-- the current definition, including the security_invoker setting.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_orders cascade;
create or replace view public.v_ui_orders as
  select
    o.id,
    o.code,
    o.customer_id,
    c.name                                as customer_name,
    c.name                                as customer,
    o.model,
    o.model                               as model_name,
    o.unit_price,
    o.unit_price                          as piece_price,
    o.quantity,
    o.order_date,
    o.due_date,
    o.closed_at,
    o.status,
    o.notes,
    o.template_id,
    o.model_image_path,
    coalesce(dq.delivered, 0)             as delivered_quantity,
    coalesce(dq.delivered, 0)             as delivered,
    coalesce(fq.finished, 0)              as finished_quantity,
    coalesce(cq.cut, 0)                   as cut_quantity,
    coalesce(bq.bundles, 0)               as bundle_count,
    /* الجاهز للتسليم = اللي خلّص آخر مرحلة ولسه ما اتسلمش. */
    coalesce(rq.ready, 0)                 as ready_quantity,
    case when o.quantity > 0
         then round(coalesce(cq.cut, 0)::numeric / o.quantity * 100)::integer
         else 0 end                       as cut_percent
  from public.production_orders o
  join public.customers c on c.id = o.customer_id
  left join lateral (
    select sum(d.quantity)::integer as delivered
    from public.deliveries d where d.order_id = o.id
  ) dq on true
  left join lateral (
    select sum(b.quantity)::integer as cut
    from public.bundles b where b.order_id = o.id
  ) cq on true
  left join lateral (
    select count(*)::integer as bundles
    from public.bundles b where b.order_id = o.id
  ) bq on true
  left join lateral (
    /* المرحلة النهائية هي آخر seq في خطة الأمر — الجدول مالوش is_final. */
    select sum(wr.accepted)::integer as finished
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles b on b.id = wa.bundle_id
    join public.production_order_stages s
      on s.order_id = b.order_id and s.stage_code = wa.stage_code
    where b.order_id = o.id
      and s.seq = (select max(s2.seq) from public.production_order_stages s2
                    where s2.order_id = o.id)
  ) fq on true
  left join lateral (
    select coalesce(fq2.finished, 0) - coalesce(dq2.delivered, 0) as ready
    from (select coalesce(sum(wr.accepted), 0)::integer as finished
            from public.work_receipts wr
            join public.work_assignments wa on wa.id = wr.assignment_id
            join public.bundles b on b.id = wa.bundle_id
            join public.production_order_stages s
              on s.order_id = b.order_id and s.stage_code = wa.stage_code
           where b.order_id = o.id
             and s.seq = (select max(s3.seq) from public.production_order_stages s3
                           where s3.order_id = o.id)) fq2,
         (select coalesce(sum(d.quantity), 0)::integer as delivered
            from public.deliveries d where d.order_id = o.id) dq2
  ) rq on true;

alter view public.v_ui_orders set (security_invoker = true);

grant select on public.v_ui_orders to authenticated, anon;
