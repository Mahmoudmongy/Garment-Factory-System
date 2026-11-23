-- ============================================================================
-- 0026 — the worker's own queue, and the three ways a worker can be paid
--
-- Until now a bundle only reached a worker when the foreman assigned it by hand.
-- The floor needs the opposite: cutting publishes the work, every worker sees the
-- bundles whose next stage is *their* stage and that are actually ready, takes one,
-- and hands it back. A stage that depends on another stays hidden until the
-- predecessor has been received with accepted pieces — the dependency check in
-- rpc_assign_bundle already enforces that, this migration only makes the ready set
-- visible so the worker is not offered work they would be refused.
--
-- Pay: the factory pays some people per piece, some monthly, some weekly. The
-- table could already hold a monthly salary but had no way to say which basis
-- applies, and no weekly column at all.
-- ============================================================================

-- ---------------------------------------------------------------- pay basis
-- piece_rate/monthly_salary already exist. weekly_salary and the discriminator
-- are what was missing; keeping all three amounts lets a person switch basis
-- without losing the history of what they used to earn.
alter table public.employee_pay_terms
  add column if not exists weekly_salary public.money_amt not null default 0,
  add column if not exists pay_basis text not null default 'piece',
  -- Insertion order, used to break ties between terms saved on the same day.
  -- created_at cannot do it: it defaults to now(), which is frozen for the whole
  -- transaction, so two terms saved together carry the same timestamp.
  add column if not exists rev bigserial;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'employee_pay_terms_basis_chk') then
    alter table public.employee_pay_terms
      add constraint employee_pay_terms_basis_chk
      check (pay_basis in ('piece','monthly','weekly'));
  end if;
end $$;

-- A salaried person still needs a per-stage rate of 0, not a stale piece rate, or
-- their wages would be counted twice (once by the salary run, once per piece).
--
-- rev breaks the tie when two terms share an effective date, which happens
-- whenever somebody switches basis twice in one day: without it the "newest" term
-- is whichever row the planner happened to return first.
create or replace function public.fn_pay_basis(p_employee uuid, p_on date default public.fn_today())
returns text language sql stable as $$
  select coalesce(
    (select t.pay_basis from public.employee_pay_terms t
      where t.employee_id = p_employee and t.stage_key is null and t.effective_from <= p_on
      order by t.effective_from desc, t.rev desc limit 1),
    (select t.pay_basis from public.employee_pay_terms t
      where t.employee_id = p_employee and t.effective_from <= p_on
      order by t.stage_key nulls first, t.effective_from desc, t.rev desc limit 1),
    'piece')
$$;

-- ---------------------------------------------------------------- what is ready
-- One row per (bundle, stage) that the bundle can start right now: dependencies
-- met, not already received, and nobody holding it. This is the single definition
-- of "ready" that the queue view, the claim RPC and the UI all read, so the
-- screen can never offer something the claim would then refuse.
-- security_invoker keeps the policies of the tables underneath in force; without
-- it the view would run as its owner and hand a worker the whole floor.
create or replace view public.v_stage_readiness with (security_invoker = true) as
  select b.id as bundle_id, b.code as bundle_code, b.order_id, b.size, b.colour,
         nullif(coalesce(b.colour_label, b.colour), '') as colour_label,
         b.quantity, b.status as bundle_status, b.cut_date,
         o.code as order_code, o.model_name, c.name as customer_name,
         s.code as stage_code, s.name_ar as stage_name, s.seq as stage_seq,
         s.piece_price, s.is_final,
         -- Ready means both halves: nobody has taken this stage yet, *and* every
         -- named predecessor has been received with at least one accepted piece.
         -- The dependency half lives in waiting_on; repeating it here keeps
         -- can_start honest, so nothing can filter on it alone and be wrong.
         not exists (select 1 from public.work_assignments wa
                      where wa.bundle_id = b.id and wa.stage_code = s.code)
         and not exists (
           select 1 from unnest(s.depends_on) d
            where not exists (select 1 from public.work_assignments wa
                               where wa.bundle_id = b.id and wa.stage_code = d
                                 and wa.received_at is not null and wa.accepted_qty > 0))
           as can_start,
         exists (select 1 from public.work_assignments wa
                  where wa.bundle_id = b.id and wa.stage_code = s.code
                    and wa.received_at is not null) as stage_done,
         exists (select 1 from public.work_assignments wa
                  where wa.bundle_id = b.id and wa.stage_code = s.code
                    and wa.received_at is null) as stage_held,
         (select e.name from public.work_assignments wa
            join public.employees e on e.id = wa.employee_id
           where wa.bundle_id = b.id and wa.stage_code = s.code
             and wa.received_at is null limit 1) as held_by,
         -- Named stages this bundle is still waiting on, for a readable "waiting
         -- for collar" hint instead of a silent absence from the queue.
         (select array_agg(d order by d)
            from unnest(s.depends_on) d
           where not exists (select 1 from public.work_assignments wa
                              where wa.bundle_id = b.id and wa.stage_code = d
                                and wa.received_at is not null and wa.accepted_qty > 0))
           as waiting_on
    from public.bundles b
    join public.production_orders o on o.id = b.order_id
    join public.customers c on c.id = o.customer_id
    join public.production_order_stages s on s.order_id = b.order_id
   where b.status <> 'cancelled' and o.status <> 'cancelled';

grant select on public.v_stage_readiness to authenticated;

-- ---------------------------------------------------------------- the worker's queue
-- What a given employee may take right now. craft_stages empty means "any stage",
-- which is how 0024 defined it. A stage that is already done or already held is
-- not offered; a stage whose predecessors are unfinished is not offered either,
-- so the list and the claim agree by construction.
create or replace function public.fn_worker_queue(p_employee uuid, p_on date default public.fn_today())
returns table (
  bundle_id uuid, bundle_code text, order_id uuid, order_code text, model_name text,
  customer_name text, size text, colour text, colour_label text, quantity numeric,
  stage_code text, stage_name text, stage_seq int, piece_rate public.money_amt,
  is_final boolean, cut_date date
) language sql stable security definer set search_path = public as $$
  select r.bundle_id, r.bundle_code, r.order_id, r.order_code, r.model_name,
         r.customer_name, r.size, r.colour, r.colour_label, r.quantity,
         r.stage_code, r.stage_name, r.stage_seq,
         public.fn_piece_rate(p_employee, r.stage_code, p_on) as piece_rate,
         r.is_final, r.cut_date
    from public.v_stage_readiness r
    join public.employees e on e.id = p_employee
   where r.can_start
     and not r.stage_done
     and not r.stage_held
     and (coalesce(array_length(e.craft_stages, 1), 0) = 0
          or r.stage_code = any (e.craft_stages))
     and not exists (select 1 from public.work_assignments wa
                      where wa.bundle_id = r.bundle_id and wa.stage_code = r.stage_code)
   order by r.cut_date, r.bundle_code, r.stage_seq
$$;

-- ---------------------------------------------------------------- scan resolution
-- A scanned value can be a bundle barcode (GFBND0124), a bare bundle code
-- (BND0124) or a piece code (MM0001). All three must land on the same bundle,
-- because the label on the bag and the label on the piece are different formats.
create or replace function public.rpc_scan_bundle(p_code text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_bundle uuid; v_raw text;
begin
  v_raw := upper(trim(coalesce(p_code, '')));
  if v_raw = '' then perform public.fn_raise('E_CODE_REQUIRED'); end if;

  select id into v_bundle from public.bundles
   where barcode = v_raw or code = v_raw or barcode = 'GF' || v_raw
   limit 1;

  if v_bundle is null then
    -- Fall back to a piece code; one piece identifies its bundle.
    select bundle_id into v_bundle from public.operational_codes
     where code = v_raw limit 1;
  end if;
  if v_bundle is null then perform public.fn_raise('E_BUNDLE_NOT_FOUND', v_raw); end if;

  return jsonb_build_object(
    'bundle_id', v_bundle,
    'bundle_code', (select code from public.bundles where id = v_bundle),
    'order_id', (select order_id from public.bundles where id = v_bundle),
    'open_assignment', (select wa.id from public.work_assignments wa
                         where wa.bundle_id = v_bundle and wa.received_at is null limit 1),
    'held_by', (select e.name from public.work_assignments wa
                  join public.employees e on e.id = wa.employee_id
                 where wa.bundle_id = v_bundle and wa.received_at is null limit 1),
    'ready_stages', (select coalesce(jsonb_agg(jsonb_build_object(
                        'code', r.stage_code, 'name', r.stage_name, 'seq', r.stage_seq)
                        order by r.stage_seq), '[]'::jsonb)
                       from public.v_stage_readiness r
                      where r.bundle_id = v_bundle and r.can_start
                        and not r.stage_done and not r.stage_held));
end $$;

-- ---------------------------------------------------------------- hand-back columns
-- The floor has two steps where the database only had one. A worker finishes and
-- *submits*; the foreman checks the pieces and *receives*. Only the foreman's
-- receipt closes the stage, because received_at is what the dependency check and
-- the wage calculation read. Keeping the worker's own numbers separate means the
-- foreman can disagree with them without rewriting what the worker reported.
alter table public.work_assignments
  add column if not exists submitted_at timestamptz,
  add column if not exists submitted_by uuid,
  add column if not exists submitted_accepted numeric(14,0),
  add column if not exists submitted_rejected numeric(14,0),
  add column if not exists submitted_rework numeric(14,0),
  add column if not exists submitted_reason text;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'wa_submitted_complete_chk') then
    alter table public.work_assignments
      add constraint wa_submitted_complete_chk check (
        submitted_at is null
        or (submitted_accepted is not null and submitted_rejected is not null
            and submitted_rework is not null
            and submitted_accepted + submitted_rejected + submitted_rework = quantity));
  end if;
end $$;

create index if not exists ix_wa_submitted on public.work_assignments (employee_id, submitted_at desc);

-- ---------------------------------------------------------------- my work
-- Everything the caller can act on, derived from their own profile — never from a
-- parameter, so one worker cannot ask for another's queue. Returns the ready
-- bundles plus the assignments they are currently holding.
create or replace function public.rpc_my_work()
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_emp uuid;
begin
  select employee_id into v_emp from public.profiles where id = auth.uid();
  if v_emp is null then perform public.fn_raise('E_NO_EMPLOYEE_LINKED'); end if;

  return jsonb_build_object(
    'employee_id', v_emp,
    'pay_basis', public.fn_pay_basis(v_emp),
    'available', (select coalesce(jsonb_agg(to_jsonb(q) order by q.cut_date, q.bundle_code, q.stage_seq), '[]'::jsonb)
                    from public.fn_worker_queue(v_emp) q),
    'holding', (select coalesce(jsonb_agg(jsonb_build_object(
                          'assignment_id', wa.id,
                          'bundle_id', wa.bundle_id,
                          'bundle_code', b.code,
                          'order_id', wa.order_id,
                          'order_code', o.code,
                          'model_name', o.model_name,
                          'size', b.size,
                          'colour', coalesce(nullif(b.colour_label, ''), b.colour),
                          'quantity', wa.quantity,
                          'stage_code', wa.stage_code,
                          'stage_name', (select s.name_ar from public.production_order_stages s
                                          where s.order_id = wa.order_id and s.code = wa.stage_code),
                          'piece_rate', wa.piece_rate,
                          'assigned_at', wa.assigned_at,
                          'submitted_at', wa.submitted_at,
                          'submitted_accepted', wa.submitted_accepted,
                          'submitted_rejected', wa.submitted_rejected)
                        order by wa.assigned_at desc), '[]'::jsonb)
                  from public.work_assignments wa
                  join public.bundles b on b.id = wa.bundle_id
                  join public.production_orders o on o.id = wa.order_id
                 where wa.employee_id = v_emp and wa.received_at is null)
  );
end $$;

-- Take a bundle for one stage. Delegates to rpc_assign_bundle so the dependency,
-- duplicate and piece-rate rules are not restated here; this only adds the two
-- checks that are specific to a worker serving themselves: the stage must be in
-- their craft list, and the stage must actually be ready right now.
create or replace function public.rpc_claim_work(p_bundle uuid, p_stage text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_emp uuid; v_craft text[];
begin
  perform public.fn_require_permission('production.self_assign');
  select employee_id, craft_stages into v_emp, v_craft
    from public.profiles pr join public.employees e on e.id = pr.employee_id
   where pr.id = auth.uid();
  if v_emp is null then perform public.fn_raise('E_NO_EMPLOYEE_LINKED'); end if;

  if coalesce(array_length(v_craft, 1), 0) > 0 and not (p_stage = any (v_craft)) then
    perform public.fn_raise('E_STAGE_NOT_YOUR_CRAFT', p_stage);
  end if;

  if not exists (select 1 from public.fn_worker_queue(v_emp) q
                  where q.bundle_id = p_bundle and q.stage_code = p_stage) then
    -- Either a predecessor is still out, or somebody else already took it.
    if exists (select 1 from public.v_stage_readiness r
                where r.bundle_id = p_bundle and r.stage_code = p_stage
                  and r.waiting_on is not null) then
      perform public.fn_raise('E_STAGE_NOT_READY', p_stage);
    end if;
    perform public.fn_raise('E_BUNDLE_ALREADY_TAKEN', p_stage);
  end if;

  return public.rpc_assign_bundle(p_bundle, p_stage, v_emp);
end $$;

-- Hand it back. The worker reports what came out; the stage stays open until the
-- foreman receives, so a bundle cannot skip the check by being submitted.
create or replace function public.rpc_submit_work(
  p_assignment uuid, p_accepted numeric, p_rejected numeric default 0,
  p_rework numeric default 0, p_reason text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_emp uuid; v_qty numeric; v_owner uuid; v_submitted timestamptz;
begin
  perform public.fn_require_permission('production.self_submit');
  select employee_id into v_emp from public.profiles where id = auth.uid();
  if v_emp is null then perform public.fn_raise('E_NO_EMPLOYEE_LINKED'); end if;

  select quantity, employee_id, submitted_at into v_qty, v_owner, v_submitted
    from public.work_assignments where id = p_assignment and received_at is null;
  if v_qty is null then perform public.fn_raise('E_ASSIGNMENT_OPEN_NOT_FOUND'); end if;
  if v_owner <> v_emp then perform public.fn_raise('E_NOT_YOUR_WORK'); end if;
  if v_submitted is not null then perform public.fn_raise('E_ALREADY_SUBMITTED'); end if;

  if coalesce(p_accepted, 0) + coalesce(p_rejected, 0) + coalesce(p_rework, 0) <> v_qty then
    perform public.fn_raise('E_QTY_MISMATCH', v_qty::text);
  end if;
  if coalesce(p_rejected, 0) > 0 and coalesce(trim(p_reason), '') = '' then
    perform public.fn_raise('E_REJECT_REASON_REQUIRED');
  end if;

  update public.work_assignments set
    submitted_at = now(), submitted_by = auth.uid(),
    submitted_accepted = coalesce(p_accepted, 0),
    submitted_rejected = coalesce(p_rejected, 0),
    submitted_rework = coalesce(p_rework, 0),
    submitted_reason = nullif(trim(p_reason), '')
  where id = p_assignment;

  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- setting the terms
-- One entry point for all three bases, so the UI never has to know which column to
-- write. The amount lands in the column its basis names and the other two are
-- zeroed: a person paid monthly must not also accrue a piece rate, or the wage
-- report would pay them twice.
create or replace function public.rpc_set_pay_terms(
  p_employee uuid, p_basis text, p_amount numeric,
  p_stage text default null, p_from date default public.fn_today()
) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.fn_require_permission('employee.payterms.manage');
  if p_basis not in ('piece','monthly','weekly') then
    perform public.fn_raise('E_PAY_BASIS_INVALID', p_basis);
  end if;
  if coalesce(p_amount, -1) < 0 then perform public.fn_raise('E_AMOUNT_NEGATIVE'); end if;
  -- A salary is a property of the person, not of one stage.
  if p_basis <> 'piece' and p_stage is not null then
    perform public.fn_raise('E_SALARY_HAS_NO_STAGE', p_stage);
  end if;

  insert into public.employee_pay_terms
    (employee_id, stage_key, piece_rate, monthly_salary, weekly_salary, pay_basis, effective_from)
  values (p_employee, p_stage,
          case when p_basis = 'piece'   then p_amount else 0 end,
          case when p_basis = 'monthly' then p_amount else 0 end,
          case when p_basis = 'weekly'  then p_amount else 0 end,
          p_basis, p_from)
  on conflict (employee_id, stage_key, effective_from) do update set
    piece_rate     = excluded.piece_rate,
    monthly_salary = excluded.monthly_salary,
    weekly_salary  = excluded.weekly_salary,
    pay_basis      = excluded.pay_basis;

  return jsonb_build_object('ok', true, 'basis', p_basis);
end $$;

-- What a person earns, whichever basis applies, for the employee screen.
create or replace function public.fn_pay_summary(p_employee uuid, p_on date default public.fn_today())
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'basis', public.fn_pay_basis(p_employee, p_on),
    'piece_rate', coalesce((select t.piece_rate from public.employee_pay_terms t
                             where t.employee_id = p_employee and t.effective_from <= p_on
                             order by t.effective_from desc, t.rev desc limit 1), 0),
    'monthly_salary', coalesce((select t.monthly_salary from public.employee_pay_terms t
                                 where t.employee_id = p_employee and t.effective_from <= p_on
                                 order by t.effective_from desc, t.rev desc limit 1), 0),
    'weekly_salary', coalesce((select t.weekly_salary from public.employee_pay_terms t
                                where t.employee_id = p_employee and t.effective_from <= p_on
                                order by t.effective_from desc, t.rev desc limit 1), 0))
$$;
