-- The stage template contract, enforced where it cannot be skipped.
--
-- The editor already refuses duplicate codes, unknown dependencies and empty
-- names, but it is only one caller. Anything talking to the API directly could
-- store a template whose stages depend on codes that do not exist, or on each
-- other in a cycle — and rpc_receive_work would then block those stages forever
-- with nothing on screen to explain why. So the same rules live here.
--
-- Same signature as the 0005 version, so existing callers are unaffected.
create or replace function public.rpc_save_stage_template(
  p_template uuid, p_name text, p_stages jsonb
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tpl uuid;
  v_row jsonb;
  v_codes text[] := '{}';
  v_seen text[] := '{}';
  v_code text;
  v_dep text;
  v_progress boolean;
  v_ready text[];
  v_finals int;
begin
  perform public.fn_require_permission('production.order.edit');

  if coalesce(trim(p_name), '') = '' then
    perform public.fn_raise('E_NAME_REQUIRED');
  end if;
  if p_stages is null or jsonb_array_length(p_stages) = 0 then
    perform public.fn_raise('E_STAGES_REQUIRED');
  end if;

  -- First pass: the codes themselves. Duplicates are the commonest mistake and
  -- everything below keys off these, so they are checked before anything else.
  for v_row in select * from jsonb_array_elements(p_stages) loop
    v_code := trim(coalesce(v_row->>'code', ''));
    if v_code = '' then perform public.fn_raise('E_STAGE_CODE_REQUIRED'); end if;
    if coalesce(trim(v_row->>'name_ar'), '') = '' then
      perform public.fn_raise('E_STAGE_NAME_REQUIRED', v_code);
    end if;
    if v_code = any(v_codes) then perform public.fn_raise('E_STAGE_CODE_DUP', v_code); end if;
    v_codes := v_codes || v_code;
  end loop;

  -- Second pass: a dependency must name a stage in this same template. A code
  -- from another template would never be satisfied, because order stages are
  -- snapshotted per order at creation time.
  for v_row in select * from jsonb_array_elements(p_stages) loop
    for v_dep in select jsonb_array_elements_text(coalesce(v_row->'depends_on', '[]'::jsonb)) loop
      if not (v_dep = any(v_codes)) then
        perform public.fn_raise('E_STAGE_DEP_UNKNOWN', v_dep);
      end if;
    end loop;
  end loop;

  -- Third pass: walk the graph. A cycle means no stage in it can ever start, so
  -- it is refused here rather than stored and discovered later on the floor.
  v_progress := true;
  while v_progress loop
    v_progress := false;
    for v_row in select * from jsonb_array_elements(p_stages) loop
      v_code := trim(v_row->>'code');
      continue when v_code = any(v_seen);
      v_ready := array(
        select jsonb_array_elements_text(coalesce(v_row->'depends_on', '[]'::jsonb)));
      if not exists (select 1 from unnest(v_ready) d where not (d = any(v_seen))) then
        v_seen := v_seen || v_code;
        v_progress := true;
      end if;
    end loop;
  end loop;
  if coalesce(array_length(v_seen, 1), 0) <> array_length(v_codes, 1) then
    perform public.fn_raise('E_STAGE_DEP_CYCLE',
      array_to_string(array(select unnest(v_codes) except select unnest(v_seen)), ','));
  end if;

  -- Two final stages would make "is the order finished?" ambiguous.
  select count(*) into v_finals
    from jsonb_array_elements(p_stages) x
   where coalesce((x->>'is_final')::boolean, false);
  if v_finals > 1 then perform public.fn_raise('E_STAGE_MULTI_FINAL'); end if;

  if p_template is null then
    insert into public.stage_templates (name_ar) values (trim(p_name)) returning id into v_tpl;
  else
    update public.stage_templates set name_ar = trim(p_name)
     where id = p_template returning id into v_tpl;
    if v_tpl is null then perform public.fn_raise('E_NOT_FOUND'); end if;
    delete from public.stage_template_stages where template_id = v_tpl;
  end if;

  for v_row in select * from jsonb_array_elements(p_stages) loop
    insert into public.stage_template_stages
      (template_id, seq, name_ar, code, piece_price, depends_on, is_operations, is_final)
    values (v_tpl,
      coalesce((v_row->>'seq')::int, 0),
      trim(v_row->>'name_ar'),
      trim(v_row->>'code'),
      coalesce((v_row->>'piece_price')::numeric, 0),
      coalesce((select array_agg(x) from jsonb_array_elements_text(v_row->'depends_on') x), '{}'),
      coalesce((v_row->>'is_operations')::boolean, false),
      coalesce((v_row->>'is_final')::boolean, false));
  end loop;

  return jsonb_build_object('id', v_tpl, 'stages', jsonb_array_length(p_stages));
end $$;
