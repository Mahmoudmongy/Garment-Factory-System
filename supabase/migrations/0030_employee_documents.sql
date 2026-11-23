-- Employee ID documents: storage policies, and the path on create.
--
-- 0015 created the private `employee-documents` bucket but no policies, so an
-- upload from the browser failed with "new row violates row-level security".
-- rpc_create_employee also never carried id_document_path, so a photo taken at
-- hiring had nowhere to land.
--
-- Path convention: employee-documents/<employee code>/<file>. Putting the code
-- first means the storage policies can scope by the first path segment later
-- without a join.

-- -----------------------------------------------------------------------------
-- Storage policies
--   read   - anyone who can view employees
--   write  - anyone who can create/edit employees
--   delete - anyone who can edit employees
-- Files are private: the screen asks for a signed URL, not a public link.
-- -----------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    return;
  end if;

  drop policy if exists employee_docs_read on storage.objects;
  create policy employee_docs_read on storage.objects
    for select to authenticated
    using (
      bucket_id = 'employee-documents'
      and public.has_permission('employee.view')
    );

  drop policy if exists employee_docs_write on storage.objects;
  create policy employee_docs_write on storage.objects
    for insert to authenticated
    with check (
      bucket_id = 'employee-documents'
      and public.has_permission('employee.create')
    );

  drop policy if exists employee_docs_update on storage.objects;
  create policy employee_docs_update on storage.objects
    for update to authenticated
    using (
      bucket_id = 'employee-documents'
      and public.has_permission('employee.edit')
    );

  drop policy if exists employee_docs_delete on storage.objects;
  create policy employee_docs_delete on storage.objects
    for delete to authenticated
    using (
      bucket_id = 'employee-documents'
      and public.has_permission('employee.edit')
    );
end $$;

-- -----------------------------------------------------------------------------
-- rpc_create_employee - same contract plus the ID photo path.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_employee(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.employees;
  v_stages text[];
begin
  perform public.fn_require('employee.create');

  v_prev := public.fn_replay('rpc_create_employee', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'full_name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'employee name is required');
  end if;

  select coalesce(array_agg(value), '{}')
    into v_stages
    from jsonb_array_elements_text(coalesce(p -> 'craft_stages', '[]'::jsonb)) as value;

  insert into public.employees
    (code, full_name, job_title, department, employment_type, phone, phone2,
     start_date, craft_stages, id_document_path, created_by)
  values (
    public.fn_next_code('EMP'),
    btrim(p ->> 'full_name'),
    nullif(btrim(coalesce(p ->> 'job_title', '')), ''),
    nullif(btrim(coalesce(p ->> 'department', '')), ''),
    nullif(btrim(coalesce(p ->> 'employment_type', '')), ''),
    nullif(btrim(coalesce(p ->> 'phone', '')), ''),
    nullif(btrim(coalesce(p ->> 'phone2', '')), ''),
    nullif(p ->> 'start_date', '')::date,
    v_stages,
    nullif(btrim(coalesce(p ->> 'id_document_path', '')), ''),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'employees', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_employee', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

grant execute on function public.rpc_create_employee(jsonb, text) to authenticated;

-- -----------------------------------------------------------------------------
-- rpc_update_employee - same contract plus the ID photo path, so the upload can
-- attach the photo right after the employee row exists (the path needs the code).
-- -----------------------------------------------------------------------------
create or replace function public.rpc_update_employee(p_id uuid, p_patch jsonb, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.employees;
  v_new public.employees;
  v_stages text[];
begin
  perform public.fn_require('employee.edit');

  select * into v_old from public.employees where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  if p_patch ? 'craft_stages' then
    select coalesce(array_agg(value), '{}')
      into v_stages
      from jsonb_array_elements_text(coalesce(p_patch -> 'craft_stages', '[]'::jsonb)) as value;
  else
    v_stages := v_old.craft_stages;
  end if;

  update public.employees set
    full_name  = coalesce(nullif(btrim(coalesce(p_patch ->> 'full_name', '')), ''), full_name),
    job_title  = case when p_patch ? 'job_title'
                      then nullif(btrim(coalesce(p_patch ->> 'job_title', '')), '')
                      else job_title end,
    department = case when p_patch ? 'department'
                      then nullif(btrim(coalesce(p_patch ->> 'department', '')), '')
                      else department end,
    phone      = case when p_patch ? 'phone'
                      then nullif(btrim(coalesce(p_patch ->> 'phone', '')), '')
                      else phone end,
    phone2     = case when p_patch ? 'phone2'
                      then nullif(btrim(coalesce(p_patch ->> 'phone2', '')), '')
                      else phone2 end,
    id_document_path = case when p_patch ? 'id_document_path'
                      then nullif(btrim(coalesce(p_patch ->> 'id_document_path', '')), '')
                      else id_document_path end,
    notes      = case when p_patch ? 'notes'
                      then nullif(btrim(coalesce(p_patch ->> 'notes', '')), '')
                      else notes end,
    craft_stages = v_stages,
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'employees', p_id::text, to_jsonb(v_old), to_jsonb(v_new), p_reason);
  return to_jsonb(v_new);
end;
$$;

grant execute on function public.rpc_update_employee(uuid, jsonb, text) to authenticated;

-- -----------------------------------------------------------------------------
-- v_ui_workers - the same row plus the ID photo path, so the worker screen can
-- show the card without a second round trip.
-- -----------------------------------------------------------------------------
create or replace view public.v_ui_workers as
  select
    e.id,
    e.code,
    e.full_name,
    e.full_name                          as name,
    e.job_title,
    e.department,
    e.phone,
    e.phone2,
    e.start_date,
    e.status,
    /* الشاشات القديمة بتفلتر على kind = 'worker' و is_active، والجدول مالوش
       العمودين دول. بنشتقهم من status عشان الشاشات تفضل زي ما هي. */
    'worker'::text                       as kind,
    (e.status = 'active')                as is_active,
    e.craft_stages,
    coalesce(w.earned, 0)                as earnings_total,
    coalesce(w.earned, 0) - coalesce(p.paid, 0) as remaining_due,
    coalesce(w.earned, 0) - coalesce(p.paid, 0) as balance,
    coalesce(w.accepted, 0)              as accepted_total,
    coalesce(w.rejected, 0)              as rejected_total,
    coalesce(w.earned, 0)                as earned_total,
    coalesce(p.paid, 0)                  as paid_total,
    e.id_document_path
  from public.employees e
  left join lateral (
    select sum(wr.amount)::numeric as earned,
           sum(wr.accepted)::integer as accepted,
           sum(wr.rejected)::integer as rejected
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
    where wa.employee_id = e.id
  ) w on true
  left join lateral (
    select sum(wp.amount)::numeric as paid
    from public.worker_payments wp where wp.employee_id = e.id
  ) p on true;

-- `create or replace view` resets the view's options, so the invoker rule that
-- 0019 set has to be restated or the view silently starts running as its owner
-- and bypasses row-level security.
alter view public.v_ui_workers set (security_invoker = true);
