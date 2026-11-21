-- ============================================================================
-- 0024 — employee craft stages, ID document, second phone
--
-- The reference employee form captures three things our schema had nowhere to
-- put: which production stages the person actually works (craft_stages), a
-- scanned ID card, and a second phone. A worker with craft_stages set must only
-- be offered those stages; an empty list means "every stage", which is how the
-- reference behaves and why the field is nullable-by-emptiness rather than a
-- separate flag.
-- ============================================================================

alter table public.employees
  add column if not exists phone2 text,
  add column if not exists craft_stages text[] not null default '{}'::text[],
  add column if not exists id_document_path text,
  add column if not exists status text not null default 'active';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'employees_status_chk') then
    alter table public.employees
      add constraint employees_status_chk check (status in ('active','inactive','archived'));
  end if;
end $$;

-- The craft list has to name real stages; a typo would silently hide the worker
-- from every stage picker.
create or replace function public.fn_check_craft_stages() returns trigger
language plpgsql as $$
begin
  if new.craft_stages is not null then
    if exists (select 1 from unnest(new.craft_stages) s
                where not exists (select 1 from public.stage_template_stages d
                                   where d.code = s)) then
      perform public.fn_raise('E_UNKNOWN_STAGE');
    end if;
  end if;
  return new;
end $$;

drop trigger if exists trg_emp_craft_stages on public.employees;
create trigger trg_emp_craft_stages before insert or update of craft_stages
  on public.employees for each row execute function public.fn_check_craft_stages();

-- ---------------------------------------------------------------- create/update
-- The reference posts one object: {full_name, job_title, craft_stages, phone,
-- phone2, start_date}. Keep p_name/p_phone working so older callers do not break,
-- but accept the reference names as the primary ones.
-- The old narrower signatures must go first: with every parameter defaulted they
-- would sit alongside the new one and make `rpc_create_employee(a,b,c)` ambiguous.
drop function if exists public.rpc_create_employee(text, text, text, text, date);
drop function if exists public.rpc_update_employee(uuid, text, text, text, boolean);

create or replace function public.rpc_create_employee(
  p_name text default null,
  p_kind text default 'worker',
  p_job_title text default null,
  p_phone text default null,
  p_hired_on date default null,
  p_full_name text default null,
  p_phone2 text default null,
  p_start_date date default null,
  p_craft_stages text[] default '{}'::text[],
  p_patch jsonb default '{}'::jsonb,
  p_key text default null
) returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_id uuid; v_prefix text; v_name text; v_start date;
begin
  perform public.fn_require_permission('employee.create');
  v_name := coalesce(nullif(trim(p_full_name), ''), nullif(trim(p_name), ''));
  if v_name is null then perform public.fn_raise('E_NAME_REQUIRED'); end if;
  v_start := coalesce(p_start_date, p_hired_on);

  v_prefix := case when p_kind = 'worker' then 'W' else 'EMP' end;
  insert into public.employees (code, name, kind, job_title, phone, phone2,
                                hired_on, craft_stages)
  values (public.fn_next_code(v_prefix), v_name, p_kind, p_job_title,
          p_phone, p_phone2, v_start, coalesce(p_craft_stages, '{}'))
  returning id into v_id;

  if p_patch is not null and p_patch <> '{}'::jsonb then
    update public.employees set
      id_document_path = coalesce(p_patch ->> 'id_document_path', id_document_path)
     where id = v_id;
  end if;

  return jsonb_build_object('id', v_id,
    'code', (select code from public.employees where id = v_id));
end $$;

create or replace function public.rpc_update_employee(
  p_id uuid,
  p_name text default null,
  p_job_title text default null,
  p_phone text default null,
  p_is_active boolean default null,
  p_patch jsonb default null,
  p_reason text default null
) returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_row public.employees;
begin
  perform public.fn_require_permission('employee.edit');

  update public.employees set
    name         = coalesce(nullif(trim(p_name), ''), name),
    job_title    = coalesce(p_job_title, job_title),
    phone        = coalesce(p_phone, phone),
    is_active    = coalesce(p_is_active, is_active),
    phone2       = case when p_patch ? 'phone2' then p_patch ->> 'phone2' else phone2 end,
    craft_stages = case when p_patch ? 'craft_stages'
                        then coalesce((select array_agg(x) from jsonb_array_elements_text(p_patch -> 'craft_stages') x), '{}')
                        else craft_stages end,
    id_document_path = coalesce(p_patch ->> 'id_document_path', id_document_path),
    status       = case when coalesce(p_is_active, is_active) is false then 'inactive'
                        when coalesce(p_is_active, is_active) is true then 'active'
                        else status end
   where id = p_id
  returning * into v_row;
  if v_row.id is null then perform public.fn_raise('E_NOT_FOUND', 'employee'); end if;

  if p_reason is not null and trim(p_reason) <> '' then
    insert into public.audit_log (actor_id, table_name, row_pk, action, diff)
    values (auth.uid(), 'employees', p_id::text, 'update',
            jsonb_build_object('reason', trim(p_reason),
                               'patch', coalesce(p_patch, '{}'::jsonb),
                               'via', 'rpc_update_employee'));
  end if;

  return jsonb_build_object('ok', true);
end $$;

-- The list and the detail screen both read the view, not the table, so the new
-- columns have to travel through it. Rebuild it with the same guards as 0023:
-- security_invoker, and pay columns masked for anyone without payroll rights.
-- A drop is required: the new columns change the position of the existing ones,
-- and `create or replace` refuses to reorder.
drop view if exists public.v_workers;
create view public.v_workers with (security_invoker = true) as
select e.id, e.code, e.name, e.kind, e.job_title, e.phone, e.phone2, e.is_active,
       e.craft_stages, e.status, e.hired_on,
       case when pay then coalesce(w.earned, 0::numeric) end as earned_total,
       case when pay then coalesce(p.paid, 0::numeric) end as paid_total,
       case when pay then coalesce(w.earned, 0::numeric) - coalesce(p.paid, 0::numeric) end as remaining_due,
       coalesce(w.accepted, 0::numeric) as accepted_total,
       coalesce(w.rejected, 0::numeric) as rejected_total,
       pr.id is not null as has_login, pr.username as login_username,
       pay as can_see_pay
  from public.employees e
  left join public.profiles pr on pr.employee_id = e.id
  cross join lateral (
    select public.has_permission('worker.financial.view')
        or e.id = (select employee_id from public.profiles where id = auth.uid()) as pay) vis
  left join lateral (
    select sum(wa.wage_amount::numeric) as earned,
           sum(wa.accepted_qty) as accepted,
           sum(wa.rejected_qty) as rejected
      from public.work_assignments wa
     where wa.employee_id = e.id and wa.received_at is not null) w on true
  left join lateral (
    select -sum(t.amount) as paid
      from public.financial_transactions t
     where t.employee_id = e.id and t.category = 'worker_payment'
       and t.reverses_id is null
       and not exists (select 1 from public.financial_transactions r where r.reverses_id = t.id)) p on true
 where public.has_permission('employee.view')
    or public.has_permission('worker.financial.view')
    or e.id = (select employee_id from public.profiles where id = auth.uid());

-- A dropped view takes its grants with it, unlike `create or replace`. Without
-- this the list screen fails for every signed-in user with "permission denied".
grant select on public.v_workers to authenticated;
