-- One parallel attempt, driven by tools/run_concurrency_local.sh. Prints RESULT OK or
-- RESULT BLOCKED; the runner counts them. Ids come from the fixture.
\set ON_ERROR_STOP on

select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

do $$
begin
  perform public.rpc_record_expense(jsonb_build_object(
    'amount', 40000,
    'account', '99990000-0000-0000-0000-000000000001',
    'category', (select id from public.expense_categories where code = 'RACEFUNDCAT'),
    'date', current_date,
    'description', 'RACEFUND withdrawal'));
  raise notice 'RESULT OK';
exception when others then
  raise notice 'RESULT BLOCKED';
end $$;
