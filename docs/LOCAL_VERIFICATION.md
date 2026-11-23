# Local verification (no Supabase project needed)

The repo previously had **zero** runtime proof: the SQL was written but never executed. Two scripts
close that gap using Docker + stock Postgres 15. Neither script touches a real Supabase project.

## Run it

```bash
tools/run_db_tests_local.sh --keep     # shim + 28 migrations + 128 SQL assertions,
                                       # analyser self test, then both race checks
tools/run_concurrency_local.sh --dsn URL   # just the races, against any Postgres
```

Expected tail of the first script:

```
   OK   001_foundation.test.sql  # 0 of 22 assertions failed
   OK   002_money.test.sql       # 0 of 37 assertions failed
   OK   003_inventory_production.test.sql  # 0 of 31 assertions failed
   OK   004_invoicing.test.sql   # 0 of 38 assertions failed
== analyser self test ==
SELF TEST: every known read shape resolves
== concurrency ==
CONCURRENCY: all checks passed
```

Expected tail of the second:

```
CONCURRENCY: all checks passed
```

## What the shims are

| File | Purpose |
|---|---|
| `tools/local_supabase_shim.sql` | Creates roles `anon`/`authenticated`/`service_role`, the `auth` schema, `auth.users`, `auth.uid()`, `auth.role()`, `auth.jwt()` and `pgcrypto`. Mirrors what Supabase provides so the migrations can run unchanged. |
| `tools/pgtap_shim.sql` | Implements the 8 pgTAP assertions this repo uses (`plan`, `no_plan`, `ok`, `is`, `isnt`, `matches`, `cmp_ok`, `throws_ok`, `finish`) because `pgtap` is not in the stock Postgres image. Grants execute **only** to those helpers — a blanket grant would hand `anon` execute on `rpc_*` and silently break the "anon cannot call RPC" assertion. |

Both shims are development-only. They are not part of the product and are never deployed.

## Concurrency checks (docs/ARCHITECTURE.md §9)

Each check runs N independent `psql` sessions at the same time against the same rows:

| Race | Sessions | Expected |
|---|---|---|
| stock | 20 × issue 10 from 100 on hand | exactly 10 succeed, 10 refused, balance ends at 0 and never goes negative |
| credit note | 8 × credit 100 against 100 still owed | exactly 1 lands, 7 refused, invoice credited 100 total |

Both checks live in `tools/run_concurrency_local.sh`, which takes `--dsn URL` to run against
any Postgres (Docker is only needed for `tools/run_db_tests_local.sh`).

Both were real defects found by these checks. Before the locks in
`0028_balance_locks.sql`, the stock race produced 17 successes and left the balance at
-70, and the credit-note race credited 300 against a 100 invoice. Each suite was
confirmed to fail again when its lock is removed, so the checks are known to be sensitive
rather than merely green.

## What this does NOT prove

- Supabase Auth, Storage, Edge Functions and PostgREST behaviour (no Supabase project here).
- RLS as seen through PostgREST (the shim calls `set_config('role', …)` instead of a real JWT).
- Anything about production data.
