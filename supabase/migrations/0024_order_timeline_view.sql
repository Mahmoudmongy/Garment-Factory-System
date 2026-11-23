-- =============================================================================
-- 0024 — Restore v_order_timeline
--
-- The rebuilt schema dropped this view. db.js still maps `timeline` to it, but
-- the mapping was pointed at v_ui_orders, which has no order_id — so the order
-- detail page died with 42703 "column v_ui_orders.order_id does not exist" and
-- the log tab could never render.
--
-- Rebuilt against the current tables: an order is created, bundles are cut, and
-- stages are received. The old view read cut_lines, which no longer exists.
-- =============================================================================

create or replace view public.v_order_timeline as
  select o.id as order_id,
         o.created_at as at,
         'created'::text as kind,
         'اتعمل الأمر ' || o.code as description,
         null::text as actor
    from public.production_orders o
  union all
  select b.order_id,
         b.created_at,
         'cut'::text,
         'اتقص ' || b.quantity::text || ' قطعة ' || coalesce(b.color, '') || ' — ' || b.op_code,
         null::text
    from public.bundles b
   where b.status <> 'cancelled'
  union all
  select b.order_id,
         wr.created_at,
         'stage'::text,
         'مرحلة ' || coalesce(s.name_ar, wa.stage_code) || ': مقبول '
           || coalesce(wr.accepted, 0)::text
           || '، مرفوض ' || coalesce(wr.rejected, 0)::text,
         e.full_name
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    join public.bundles b on b.id = wa.bundle_id
    join public.employees e on e.id = wa.employee_id
    left join public.production_order_stages s
      on s.order_id = b.order_id and s.stage_code = wa.stage_code
  union all
  select d.order_id,
         d.created_at,
         'delivery'::text,
         'اتسلم ' || d.quantity::text || ' قطعة — ' || d.code,
         null::text
    from public.deliveries d;

grant select on public.v_order_timeline to authenticated, anon;
