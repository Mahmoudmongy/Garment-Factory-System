-- 0068 — Restore the three required warehouse records and fail clearly if one is missing.
--
-- Migration 0008 seeds these fixed warehouses. The live database later lost all
-- three rows while the schema migrations remained applied. Every stock receipt,
-- purchase and issue that resolves a warehouse through fn_warehouse_for then
-- passed NULL to inventory_transactions.warehouse_id and surfaced as a generic
-- "required field" error. Restore only missing kinds; never overwrite a user's
-- existing warehouse names, IDs, or stock history.

begin;

insert into public.warehouses (code, name, kind)
select v.code, v.name, v.kind
  from (values
    ('WH-CF', 'مخزن قماش العملاء', 'customer_fabric'),
    ('WH-FC', 'مخزن المستلزمات', 'factory_consumables'),
    ('WH-FG', 'مخزن التام', 'finished_goods')
  ) as v(code, name, kind)
 where not exists (
   select 1 from public.warehouses w where w.kind = v.kind
 )
on conflict (code) do nothing;

-- Do not let a missing/inactive warehouse masquerade as an empty required field.
-- Keep the existing function signature and grants; CREATE OR REPLACE preserves ACLs.
create or replace function public.fn_warehouse_for(p_kind text)
returns uuid
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_id uuid;
begin
  select id into v_id
    from public.warehouses
   where kind = p_kind and is_active
   order by created_at
   limit 1;

  if v_id is null then
    perform public.fn_raise(
      'E_WAREHOUSE_NOT_CONFIGURED',
      'required warehouse is not configured: ' || coalesce(p_kind, '(null)')
    );
  end if;

  return v_id;
end;
$$;

commit;
