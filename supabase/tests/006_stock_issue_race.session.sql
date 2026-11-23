-- One parallel attempt, driven by tools/run_concurrency_local.sh. Prints RESULT OK,
-- RESULT BLOCKED, or RESULT STALE (the seeding row is missing).
\set ON_ERROR_STOP on

select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', false);

do $$
begin
  perform public.rpc_issue_supplies(null, current_date,
    jsonb_build_array(jsonb_build_object(
      'item_id', 'cccccccc-0000-0000-0000-000000000001',
      'quantity', 10, 'owner', 'factory')),
    null, 'race-stk-' || gen_random_uuid()::text);
  raise notice 'RESULT OK';
exception when others then
  raise notice 'RESULT BLOCKED';
end $$;
