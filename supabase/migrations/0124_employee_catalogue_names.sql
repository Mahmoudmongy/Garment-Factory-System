-- The floor staff list was typed by hand: the same man was added twice and two
-- records still carry their Latin spelling. A duplicate worker splits his
-- production and his wage across two cards, so the catalogue holds one row per
-- person, in Arabic.
-- ---------------------------------------------------------------------------

update public.employees set full_name = 'سامح منجي'   where code = 'EMP0002';
update public.employees set full_name = 'العيسوي'     where code = 'EMP0008';
update public.employees set full_name = 'محمد صلاح'   where code = 'EMP0004';

-- EMP0007 is the same man as EMP0004 with no assignments, no payments, no
-- attendance, no absences, no pay terms and no login. Delete it only while it is
-- still empty, so the migration can never drop a working record.
do $$
declare
  v_keep uuid;
  v_dup  uuid;
  v_busy int;
begin
  select id into v_keep from public.employees where code = 'EMP0004';
  select id into v_dup  from public.employees where code = 'EMP0007';

  if v_dup is null or v_keep is null then
    return;
  end if;

  select (select count(*) from public.work_assignments    where employee_id = v_dup)
       + (select count(*) from public.worker_payments     where employee_id = v_dup)
       + (select count(*) from public.employee_attendance  where employee_id = v_dup)
       + (select count(*) from public.employee_absences    where employee_id = v_dup)
       + (select count(*) from public.employee_pay_terms   where employee_id = v_dup)
       + (select count(*) from public.profiles            where employee_id = v_dup)
    into v_busy;

  if v_busy > 0 then
    return;
  end if;

  perform public.fn_audit('delete_duplicate', 'employees', v_dup::text,
                          (select to_jsonb(e) from public.employees e where e.id = v_dup),
                          jsonb_build_object('kept', v_keep));
  delete from public.employees where id = v_dup;
end;
$$;
