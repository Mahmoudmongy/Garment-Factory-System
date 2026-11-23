-- One parallel attempt, driven by tools/run_concurrency_local.sh. Prints RESULT OK or
-- RESULT BLOCKED; the runner counts them. Ids come from the fixture, so no psql
-- variable is needed (they cannot be interpolated inside a $$ body anyway).
\set ON_ERROR_STOP on

select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

do $$
begin
  perform public.rpc_create_credit_note(
    '20000000-0000-0000-0000-000000000002', 100, 'race credit',
    '40000000-0000-0000-0000-000000000001');
  raise notice 'RESULT OK';
exception when others then
  raise notice 'RESULT BLOCKED';
end $$;
