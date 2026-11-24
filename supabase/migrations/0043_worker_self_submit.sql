-- =============================================================================
-- 0043 — a worker can hand their own work back
--
-- rpc_receive_work required `production.receive`, which only the foreman and the
-- managers hold. The worker role holds `production.self_submit` instead — so the
-- "تسليم الشغل" button on شغلي was always going to be refused, and the worker
-- could claim a bundle and then be stuck holding it forever.
--
-- The permission model already said what should happen: a worker submits their
-- own assignment (self_submit), a foreman receives other people's work
-- (receive). This migration makes the RPC enforce exactly that split instead of
-- demanding the foreman's permission from everybody.
--
-- Ownership is checked, not assumed. Holding self_submit is not enough to post a
-- receipt against a colleague's assignment.
-- =============================================================================

create or replace function public.rpc_receive_work(
  p_assignment uuid,
  p_accepted integer,
  p_rejected integer,
  p_rework integer,
  p_date date default null,
  p_reject_reasons jsonb default '[]'::jsonb,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_row    public.work_receipts;
  v_total  integer;
  v_amount numeric;
  v_r      jsonb;
  v_mine   boolean;
begin
  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;

  /* Whose work is this? A worker submitting their own job needs self_submit; a
     foreman receiving someone else's needs receive. Both are checked against the
     assignment's owner, never against who happens to be signed in. */
  v_mine := exists (
    select 1 from public.profiles p
     where p.id = auth.uid()
       and p.employee_id = v_assign.employee_id
  );

  if v_mine then
    perform public.fn_require('production.self_submit');
  else
    perform public.fn_require('production.receive');
  end if;

  if v_assign.status <> 'open' then
    perform public.fn_raise('E_INVALID', 'this assignment was already received');
  end if;

  if coalesce(p_accepted, 0) < 0
     or coalesce(p_rejected, 0) < 0
     or coalesce(p_rework, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'quantities cannot be negative');
  end if;

  v_total := coalesce(p_accepted, 0) + coalesce(p_rejected, 0) + coalesce(p_rework, 0);
  if v_total <> v_assign.quantity then
    perform public.fn_raise('E_QUANTITY_MISMATCH',
      'accepted + rejected + rework must equal ' || v_assign.quantity);
  end if;

  if coalesce(p_rejected, 0) > 0
     and jsonb_array_length(coalesce(p_reject_reasons, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'pick a reject reason');
  end if;

  v_amount := public.fn_money(coalesce(p_accepted, 0) * coalesce(v_assign.rate, 0));

  insert into public.work_receipts
    (assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
  values
    (p_assignment, coalesce(p_accepted, 0), coalesce(p_rejected, 0),
     coalesce(p_rework, 0), v_amount, coalesce(p_date, current_date), auth.uid())
  returning * into v_row;

  for v_r in select * from jsonb_array_elements(coalesce(p_reject_reasons, '[]'::jsonb))
  loop
    if coalesce((v_r ->> 'qty')::integer, 0) > 0 then
      insert into public.work_receipt_rejects (receipt_id, reason_code, qty)
      values (v_row.id, v_r ->> 'reason_code', (v_r ->> 'qty')::integer)
      on conflict (receipt_id, reason_code)
        do update set qty = public.work_receipt_rejects.qty + excluded.qty;
    end if;
  end loop;

  update public.work_assignments set status = 'received' where id = p_assignment;

  perform public.fn_audit('receive', 'work_receipts', v_row.id::text, null, to_jsonb(v_row));
  return jsonb_build_object('id', v_row.id, 'amount', v_amount, 'bonus', 0,
                            'submitted_by_worker', v_mine);
end;
$$;

revoke all on function public.rpc_receive_work(uuid, integer, integer, integer, date, jsonb, text) from public, anon;
grant execute on function public.rpc_receive_work(uuid, integer, integer, integer, date, jsonb, text) to authenticated;
