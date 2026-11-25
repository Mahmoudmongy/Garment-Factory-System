begin;
select plan(8);

select ok(
  exists (select 1 from public.permissions where key = 'screen.workers.view'),
  'worker screen visibility permission exists'
);
select ok(
  exists (select 1 from public.permissions where key = 'screen.my_work.view'),
  'personal work screen visibility permission exists'
);
select ok(
  exists (
    select 1 from public.role_permissions rp
    join public.roles r on r.id = rp.role_id
    where r.code = 'worker' and rp.permission_key = 'screen.my_work.view'
  ),
  'worker role keeps access to its own work screen'
);
select ok(
  exists (
    select 1 from public.role_permissions rp
    join public.roles r on r.id = rp.role_id
    where r.code = 'foreman' and rp.permission_key = 'screen.foreman.view'
  ),
  'foreman role keeps access to the foreman screen'
);
select ok(
  exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'v_ui_workers' and column_name = 'has_login'
  ),
  'worker read model exposes login existence'
);
select ok(
  exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'v_ui_workers' and column_name = 'login_username'
  ),
  'worker read model exposes visible login username'
);
select ok(
  exists (select 1 from public.permissions where key = 'screen.help.view'),
  'help screen visibility permission exists'
);
select ok(
  position('public.profiles' in pg_get_functiondef(
    'public.rpc_deactivate_employee(uuid,text,text)'::regprocedure
  )) > 0,
  'deactivating an employee also disables the linked login'
);

select * from finish();
rollback;
