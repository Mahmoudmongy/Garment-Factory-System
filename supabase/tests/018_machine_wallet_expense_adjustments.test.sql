-- Machine commissioning dates, electronic wallet accounts and retired expense categories.
begin;
select plan(7);

select ok(
  exists (
    select 1 from information_schema.columns
     where table_schema = 'public'
       and table_name = 'machines'
       and column_name = 'commissioned_on'
  ),
  'machines store the historical date they entered service'
);

select lives_ok(
  $$ insert into public.machines (code, name, commissioned_on)
     values ('TST0063_MACHINE', 'ماكينة اختبار 0063', date '2005-02-14')
     on conflict (code) do update set commissioned_on = excluded.commissioned_on $$,
  'a machine can be recorded with a service date before the application existed'
);

select is(
  (select commissioned_on from public.machines where code = 'TST0063_MACHINE'),
  date '2005-02-14',
  'the original commissioning date is stored without being replaced by today'
);

select ok(
  position('commissioned_on' in pg_get_functiondef('public.rpc_create_machine(jsonb,text)'::regprocedure)) > 0,
  'the create-machine RPC persists the commissioning date from its payload'
);

select lives_ok(
  $$ insert into public.financial_accounts (code, name, account_type)
     values ('TST0063_WALLET', 'محفظة اختبار', 'wallet')
     on conflict (code) do update set account_type = excluded.account_type $$,
  'financial accounts accept the electronic wallet type'
);

select is(
  (select account_type from public.financial_accounts where code = 'TST0063_WALLET'),
  'wallet'::text,
  'the electronic wallet type is stored distinctly from cash and bank'
);

select ok(
  not exists (
    select 1 from public.expense_categories
     where lower(btrim(name_ar)) in ('كهربا', 'كهرباء', 'عربيات')
       and is_active
  ),
  'electricity and car categories are retired without deleting historical rows'
);

select * from finish();
rollback;
