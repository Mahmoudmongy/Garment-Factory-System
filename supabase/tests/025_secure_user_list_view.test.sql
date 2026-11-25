-- User-list view must execute with caller privileges so underlying RLS applies.
begin;
select plan(2);

select ok(
  coalesce((
    select 'security_invoker=true' = any(c.reloptions)
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'v_ui_users' and c.relkind = 'v'
  ), false),
  'v_ui_users executes with invoker privileges'
);

select ok(
  exists (
    select 1
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'v_ui_users'
      and c.reloptions @> array['security_invoker=true']
  ),
  'RLS policies are evaluated for the caller of v_ui_users'
);

select * from finish();
rollback;
