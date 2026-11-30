-- =============================================================================
-- 0103 — Safe permanent purge for cancelled production orders with no history.
--
-- Financial documents and orders with any operational/financial dependencies
-- remain immutable in Trash. Only an empty cancelled order may be purged.
-- The append-only audit event is retained and records the purge.
-- =============================================================================
begin;

create or replace function public.rpc_purge_cancelled_order(
  p_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.production_orders;
  v_child record;
  v_has_rows boolean;
begin
  perform public.fn_require('system.user.manage');

  if p_id is null then
    perform public.fn_raise('E_REQUIRED', 'select a cancelled production order');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a purge reason of at least 3 characters is required');
  end if;

  select * into v_old
    from public.production_orders
   where id = p_id
   for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'production order not found');
  end if;
  if v_old.status <> 'cancelled' then
    perform public.fn_raise('E_INVALID', 'only cancelled production orders can be purged');
  end if;

  -- Discover every direct FK to production_orders. Keep the stage plan as the
  -- only permitted dependent data; any other reference blocks permanent purge.
  for v_child in
    select child.relname as table_name,
           child_ns.nspname as schema_name,
           child_col.attname as column_name,
           cardinality(c.conkey) as key_count
      from pg_constraint c
      join pg_class child on child.oid = c.conrelid
      join pg_namespace child_ns on child_ns.oid = child.relnamespace
      join pg_attribute child_col
        on child_col.attrelid = child.oid
       and child_col.attnum = c.conkey[1]
     where c.contype = 'f'
       and c.confrelid = 'public.production_orders'::regclass
       and child_ns.nspname = 'public'
  loop
    if v_child.table_name = 'production_order_stages'
       and v_child.column_name = 'order_id'
       and v_child.key_count = 1 then
      continue;
    end if;

    if v_child.key_count <> 1 then
      perform public.fn_raise('E_PURGE_BLOCKED',
        'the order has a complex dependent relationship and cannot be purged safely');
    end if;

    execute format(
      'select exists (select 1 from %I.%I where %I = $1)',
      v_child.schema_name, v_child.table_name, v_child.column_name
    ) into v_has_rows using p_id;

    if v_has_rows then
      perform public.fn_raise('E_PURGE_BLOCKED',
        'the cancelled order still has operational or financial history; it remains in Trash');
    end if;
  end loop;

  begin
    delete from public.production_order_stages where order_id = p_id;
    delete from public.production_orders where id = p_id;
  exception when foreign_key_violation then
    perform public.fn_raise('E_PURGE_BLOCKED',
      'the order is referenced by another record and cannot be permanently deleted');
  end;

  perform public.fn_audit(
    'purge', 'production_orders', p_id::text,
    to_jsonb(v_old), null,
    btrim(p_reason),
    jsonb_build_object('permanently_deleted', true, 'original_code', v_old.code)
  );

  return jsonb_build_object(
    'deleted', true,
    'id', p_id,
    'code', v_old.code
  );
end;
$$;

revoke all on function public.rpc_purge_cancelled_order(uuid, text) from public, anon;
grant execute on function public.rpc_purge_cancelled_order(uuid, text) to authenticated, service_role;

commit;
