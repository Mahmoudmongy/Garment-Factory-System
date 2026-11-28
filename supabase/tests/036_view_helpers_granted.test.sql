-- 036 — view reads must not die on a helper the caller cannot execute.
--
-- 030 already asserts every public view has SELECT for authenticated, and that
-- is not the same thing. 0075 made v_ui_worker_receipts security_invoker, so at
-- read time PostgreSQL checks the caller's EXECUTE on fn_receipt_paid — a grant
-- 030 never looked at. The view had SELECT and still failed with 42501 for
-- super_admin, because the refusal was on the function, not the row.
--
-- The check is a real read under the authenticated role, so it catches the whole
-- class: any view calling an owner-only helper fails here instead of in
-- production.
begin;
select plan(2);

-- The exact screen that broke: the wage screen reads this view first.
select lives_ok(
  $live$ set local role authenticated;
         select * from public.v_ui_worker_receipts limit 1; $live$,
  'v_ui_worker_receipts مقروءة بدور authenticated'
);

-- Every security_invoker view in public reads cleanly as authenticated.
select is(
  (select coalesce(string_agg(c.relname, ', ' order by c.relname), '')
     from pg_class c
     join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relkind = 'v'
      and coalesce(array_to_string(c.reloptions, ','), '') like '%security_invoker%'
      and not has_table_privilege('authenticated', c.oid, 'SELECT')),
  '',
  'مفيش view عليها security_invoker ومحرومة من grant لـauthenticated'
);

select * from finish();
rollback;
