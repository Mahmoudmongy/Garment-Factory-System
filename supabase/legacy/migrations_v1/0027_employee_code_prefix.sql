-- الموظفين كلهم بياخدوا كود EMP زي المرجع، مش W للصنايعية وEMP للإداريين.
-- الأكواد القديمة اللي بتبدأ بـ W بتتحوّل مرة واحدة، والبادئة الجديدة
-- بتتسجّل في code_counters عشان الأرقام ماتتصادمش مع اللي اتحوّل.

create or replace function public.rpc_create_employee(
  p_name text, p_kind text default 'worker', p_job_title text default null,
  p_phone text default null, p_hired_on date default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform public.fn_require_permission('employee.create');
  if coalesce(trim(p_name), '') = '' then perform public.fn_raise('E_NAME_REQUIRED'); end if;
  insert into public.employees (code, name, kind, job_title, phone, hired_on)
  values (public.fn_next_code('EMP'), trim(p_name), p_kind, p_job_title, p_phone, p_hired_on)
  returning id into v_id;
  return jsonb_build_object('id', v_id,
    'code', (select code from public.employees where id = v_id));
end $$;

do $$
declare
  r record;
  v_seq int := 0;
  v_taken text;
begin
  -- نبدأ العدّ من أكبر رقم EMP موجود أصلاً، عشان مانعملش تكرار.
  select coalesce(max(nullif(regexp_replace(code, '\D', '', 'g'), '')::int), 0)
    into v_seq
    from public.employees
   where code like 'EMP%';

  for r in select id, code from public.employees
            where code like 'W%' and code not like 'EMP%'
            order by code loop
    v_seq := v_seq + 1;
    loop
      v_taken := 'EMP' || lpad(v_seq::text, 4, '0');
      exit when not exists (select 1 from public.employees where code = v_taken);
      v_seq := v_seq + 1;
    end loop;
    update public.employees set code = v_taken where id = r.id;
  end loop;

  insert into public.code_counters (prefix, last_value) values ('EMP', v_seq)
  on conflict (prefix) do update
    set last_value = greatest(public.code_counters.last_value, excluded.last_value);
end $$;
