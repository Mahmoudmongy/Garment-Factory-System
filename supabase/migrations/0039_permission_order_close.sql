-- The order-detail screen hides "إقفال الأمر" behind production.order.close, but
-- that permission was never seeded, so the button could never render. Add it and
-- grant it to the roles that may already close an order, matching the RPC.
insert into public.permissions (key, module, description_ar)
values ('production.order.close', 'production', 'إقفال أمر تشغيل')
on conflict (key) do nothing;

-- Same roles that could already close an order through the RPC's old check.
insert into public.role_permissions (role_id, permission_key)
select rp.role_id, 'production.order.close'
  from public.role_permissions rp
 where rp.permission_key = 'production.order.edit'
on conflict do nothing;

-- Keep the RPC and the button on the same permission so they cannot drift again.
create or replace function public.rpc_close_production_order(p_id uuid, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order public.production_orders;
  v_new   public.production_orders;
  v_stage record;
begin
  perform public.fn_require('production.order.close');

  select * into v_order from public.production_orders where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'order not found');
  end if;
  if v_order.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'only open orders can be closed');
  end if;

  for v_stage in
    select s.stage_code, s.name_ar,
           coalesce(sum(wr.accepted), 0) as accepted
      from public.production_order_stages s
      left join public.work_assignments wa
             on wa.stage_code = s.stage_code
            and wa.bundle_id in (select id from public.bundles where order_id = p_id)
      left join public.work_receipts wr on wr.assignment_id = wa.id
     where s.order_id = p_id
     group by s.stage_code, s.name_ar
  loop
    if v_stage.accepted < v_order.quantity then
      perform public.fn_raise('E_STAGE_INCOMPLETE',
        'stage ' || v_stage.name_ar || ' is not finished yet');
    end if;
  end loop;

  update public.production_orders
     set status = 'completed', closed_at = now()
   where id = p_id
  returning * into v_new;

  perform public.fn_audit('close', 'production_orders', p_id::text,
                          to_jsonb(v_order), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

grant execute on function public.rpc_close_production_order(uuid, text) to authenticated;
