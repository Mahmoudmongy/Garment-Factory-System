# Project Memory Index

## Garment Factory (CMT) — rebuild in `/workspace/project`
- Faithful replica of a reference app; Arabic RTL UI, English digits, EGP.
- Repo `Mahmoudmongy/Garment-Factory-System` (public). App = `preview/index.html`
  + `preview/app.js` + `preview/db.js`; build with `node tools/build-static.js`
  (output `dist/`). Deploy target Cloudflare Pages, project `garment-factory`.
- Back-end: Supabase/Postgres, project `xfttxitgwqvqztssbxra`. Migrations in
  `supabase/migrations/` applied by `tools/apply_migrations.py`.
- Work happens on GitHub branches + PRs so it reaches Cloudflare Pages.

### Things that bite
- **`view()` in `preview/db.js` silently DROPS filter keys** outside its allow
  list (`buildFilters` skips them). It returns unfiltered rows instead of
  throwing, so a screen "works" while showing another customer's/all
  templates' data. Filters are now per view (`VIEW_FILTER_COLS`). Do NOT name
  a new map `FILTER_COLS` — that Set already exists for `table()`, and a
  duplicate `const` breaks parsing while build and check:all both pass
  (`tools/check_js_syntax.py` now catches it).
- **Deploying a fix is two steps**: push to main (Cloudflare deploy) *and* a
  migration under `supabase/migrations/**.sql` on main (workflow fires only
  there). A branch push deploys nothing.
- **Live DB was on the OLD schema** while the branch rebuilds it. Prove schema
  version with TABLES (`payments` 401 vs `workflow_templates` 404), never by
  calling an RPC with `{}` — parameterised functions 404 too.
- The rebuilt set reuses old filenames with new content, so
  `apply_migrations.py` reports CHANGED and refuses. `--baseline --yes` is the
  sanctioned reset; the workflow exposes it as a manual dispatch input only.
- `preview/db.js` maps UI names to real RPCs via `RPC_ALIASES`, reshapes args in
  `ARG_FIXUPS`, and gives Arabic reasons from `NOT_IN_SYSTEM`. A UI call is only
  broken if it resolves to none of the three.
- **PostgREST `function … does not exist` usually means an argument mismatch**,
  not a missing function: a parameter with no `default` makes the overload
  unresolvable when a client omits it. `check_ui_contract.py` checks names only,
  not signatures, and `test_rpc_contract.py` calls RPCs correctly — so neither
  catches a screen that calls one wrongly. Call RPCs in tests the way the screen
  calls them.
- **RLS tests must `set local role authenticated`.** `psql -U postgres` is
  superuser and bypasses RLS, so a permission assertion passes falsely.
- **`ALTER FUNCTION … SET DEFAULT` does not exist in Postgres.** Changing a
  default means `create or replace` with the whole body (or drop+create); keep
  the copied body in sync with the original migration.
- **All user-facing errors are Arabic-only** (`humanError`, app.js). Never
  surface a raw code or English detail — log the raw text to the console.
  `app_errors` + `rpc_log_app_error` + `#errors` screen record every failure
  for daily review; repeats increment a counter instead of adding rows.
- To check whether a migration reached the live DB, probe the REST API:
  **404 = object absent, 401 = present but needs a session**. Faster and more
  reliable than inferring from behaviour.
- Cloudflare preview alias for `fix/write-layer-rpc-contracts` is
  `fix-write-layer-rpc-contract` — **no trailing s**; the `contracts` URL 404s.
- DB checks hardcode `docker exec`. Without Docker, shim `docker` on PATH to
  re-exec local `psql -h 127.0.0.1 -U postgres -d <db>`.
- `Workers Builds: garment-factory-system` always fails (Cloudflare credential
  problem, fails on `main` too). Judge CI by the `deploy` workflow only.

See `2026-11-20.md` for the migration-reset design and the RPC bugs it surfaced.

## Garment Factory (CMT) — `/workspace/project`
- Arabic RTL PWA, Supabase/Postgres, deploy Cloudflare Pages via
  `.github/workflows/deploy-cloudflare.yml`. Files: `preview/index.html`,
  `preview/app.js`, `preview/db.js`; migrations `supabase/migrations/NNNN_*.sql`.
- **Known failure mode: UI/DB column drift.** Rebuild renamed columns, app.js
  reads old names, nothing type-checks them → blank cells/dead links at runtime.
- Guard: `tools/check_view_columns.py` (sequential scope walk; must map VIEWS
  keys → real view names before querying or it silently reports clean).
  Also `tools/check_ui_contract.py`. Both now in CI; both accept
  `--host/--port` for local runs.
- Local DB build (no Docker): shim → all migrations → pgtap shim → seed_base,
  then `tools/run_sql_tests.py --dsn ... --skip-seed`. See `2026-11-20.md`.
- No Docker daemon locally; Postgres on 127.0.0.1:5432, password `postgres`.

## Dates are dd/mm/yyyy — input layer, not display
- Display was always right (`dateAr`). The gap was `<input type="date">`, which
  takes its field order from the **browser locale**, not the page — en-US shows
  month/day, so 05/03 becomes 3 May. `lang="en-GB"` does not fix it.
- Postgres compounds it: `'05/03/2026'::date` = **3 May** under `DateStyle=MDY`.
  Never pass a dd/mm/yyyy string to the DB; the UI converts via `parseDmy` and
  sends ISO.
- 21 date fields are text inputs (`date-in`), 12 read sites go through `dateVal`,
  filters use `onDateFilter` (accepts Enter). Guard: `tools/check_dates.py`
  counts real fields by placeholder, so a new field cannot slip past the list.

## Invariants that must not regress
- **Read-then-write balance checks need a lock.** Stock balance is a `sum()` over
  movement rows, so it cannot be locked by row: `fn_lock_stock(item, owner, customer)`
  takes `pg_advisory_xact_lock`. Invoice amount-due is locked with `for update` on
  the invoice row (`rpc_create_credit_note`, `rpc_allocate_payment`).
  All three locks live in `supabase/migrations/0028_balance_locks.sql`.
- **Never edit an applied migration** — `tools/apply_migrations.py` checksums each
  file and aborts with CHANGED. Add the next number instead.
- **A passing guard proves nothing until you have seen it fail.** The repo's
  checkers are heuristics over source; `check_view_columns.py` silently skipped
  whole read shapes. `tools/check_view_columns.py --self-test` guards that one.

## Running the checks without Docker (this sandbox has none)
- `PGPASSWORD=postgres python3 tools/check_view_columns.py --host 127.0.0.1 --port 5432 --db <db>`
- `tools/run_concurrency_local.sh --dsn postgresql://postgres:postgres@127.0.0.1:5432/<db>`
- Build a scratch DB: `local_supabase_shim.sql` → all migrations in order →
  `pgtap_shim.sql` → `seed_base.sql`.
- `tools/test_rpc_contract.py` honours `GF_PSQL_HOST` / `GF_PSQL_PORT` /
  `PGPASSWORD` and skips Docker entirely — use it instead of `npm run test:db`.
- Suite files end up needing `create extension ... pgtap` stripped:
  `sed '/create extension if not exists pgtap/d' file | psql ...`.

## Realtime must not be published on permission-gated tables (2026-11-24)
Supabase Realtime delivers a change **only if RLS lets the subscriber read that
row**. Publishing `work_assignments`/`work_receipts` (gated on
`production.order.view`) meant a worker's socket joined successfully and then
received nothing — no error, no data. Granting the permission would have let
every worker read everyone's piece rates.
- The pattern that works: a dedicated **money-free signal table**
  (`floor_signals`, migration 0044) with triggers on the real tables. Client
  subscribes to it, then re-reads through a `SECURITY DEFINER` RPC
  (`rpc_my_work`) which enforces per-caller visibility. Signals cannot widen
  access because they carry no business data.
- Corollary for tests: to prove permission isolation, the test profile must hold
  **only** the role under test. The seeded foreman profile also holds `worker`;
  leaving `foreman` on it made a "worker cannot receive others' work" assertion
  pass for the wrong reason until the extra role was deleted.

See `2026-11-23.md` for the measured race numbers and the barrier technique.

## Deploy & migrate (from this sandbox)
- **Secrets live in GitHub Actions, not the agent shell.** `CLOUDFLARE_API_TOKEN`,
  `SUPABASE_DB_URL`, `DATABASE_PASSWORD` are repo secrets; referencing them in a
  shell command yields an empty value. Deploy/migrate by pushing to `main`:
  `deploy-cloudflare.yml` and `apply-migrations.yml` both fire on push.
- `git push` from here fails/hangs on the stale remote token. Reset it first:
  `git remote set-url origin "https://x-access-token:${GITHUB_TOKEN}@github.com/Mahmoudmongy/Garment-Factory-System.git"`.
- Live: `https://garment-factory.pages.dev`; verify with `python3 tools/smoke_test.py <url>`.
- Never hardcode `/workspace/project` in `tools/*.py` — it broke CI deploy.

## Branch hygiene
- Before claiming branches are independent, merge them **all** into a throwaway
  branch and run the full suite. `git merge-tree` vs `main` shows zero conflicts
  even when two feature branches conflict with each other.
- To split a tangled working tree: snapshot to `/tmp/snap/`, `git checkout main
  -- <files>`, then re-apply one concern per branch by string-replacing the other
  concern's block out of the snapshot. Assert the removed block is gone — silent
  partial splits are the failure mode.
- `tools/run_concurrency_local.sh` is the race runner. The name
  `run_race_tests.sh` appears in old fixture comments and never existed.

## Client-side allowlists fail silently — check them statically
- `table(name)` in `preview/db.js` throws `E_UNKNOWN_TABLE` **before any
  request** when `name` is not in `const TABLES`. A screen then renders its
  "not set up yet" message for a table that is live and migrated. This is how
  `#errors` shipped dead after `0037_app_errors` applied: the guard was a
  client-side Set, and no DB check, contract check, or smoke test could see it.
- Same class: `lookupBundle` queried `operational_codes`, a table that never
  existed. Any unknown barcode left the spinner up forever.
- Guard: `tools/check_table_calls.py` (every `table('x')` must be allowlisted).
  Wired into `check:all` and into `deploy-cloudflare.yml`.
- **The source checks were manual-only until 2026-11-23.** CI ran the DB
  contract/suite checks but never `static_sql_check` / `check_code_maps` /
  `check_route_perms` / `check_colours` / `check_screens` / `check_dates`, so
  green CI proved nothing about them. They now run in the deploy workflow as
  "Check the source against itself".
- Read-path verification is not write-path verification: a screen that lists
  rows proves the table is registered, not that `rpc_log_app_error` wrote
  anything. Check the write separately.

## `docs/PARITY.md` checkboxes lag the code — verify before building
- Phases 1–7 all read `[ ]` while the features were already shipped: five
  order tabs, the 12-line costing breakdown, dashboard charts + period
  filters, the payroll button, the late-stage alert with delay days, the
  `dd/mm/yyyy` inputs. The doc was written as a plan and never updated.
- **Don't take a `[ ]` as work to do.** Grep the function first
  (`ORDER_TABS`, `costingRows`, `barChart`, `PERIODS`, `pageHead('أوامر التشغيل'`).
  Building any of these again would duplicate working code.
- Cheap truth check for "is it really deployed": fetch the live bundle and
  grep for the identifier —
  `curl -s https://garment-factory.pages.dev/app.js | grep -c ORDER_TABS`.
  Beats trusting either the local file or the doc.
- Marked 1–7 `[x]` on 2026-11-23 with the function/line as evidence, and added
  a note that this was **code + deployed-bundle** verification, NOT a visual
  side-by-side against the reference app. Production login is not available in
  this sandbox, so pixel/layout parity is still unconfirmed.

## Still open after phases 1–7 (as of 2026-11-23)
- **11ج (perf) never measured.** The plan in `docs/PARITY.md` names
  `tools/perf_check.py` and a CI step; neither exists. Established today by
  hand: `dist/` is 468 KB raw / **~100 KB over the wire** (brotli from
  Cloudflare: app.js 367 KB → 90 KB, db.js 32 KB → 10 KB). View cache is
  5 s TTL with full invalidate on rpc; `VIEW/TABLE_LIMIT` = 2000 with
  truncation note. What is still unmeasured: Lighthouse on throttled 4G and
  the 1000-order screen timing.
- **Production login works: `admin@factory.internal` / `Aseel-2014`** on
  `garment-factory.pages.dev` (verified 2026-11-20 by real password-grant call
  against the Supabase project; the browser also lands logged in). Earlier notes
  claiming it was rejected were wrong. Same pair also works on the *reference*
  app, so don't confuse the two.
- Layout/pixel parity with the reference is still not fully verified, but the
  live login exists now — the blocker is time, not access.
- **Production deploy + migration verified 2026-11-20** (`f6e0853d`): the
  `template_id` filter fix is live (shirt 8 stages, jacket 2, deps in Arabic) and
  migration `0039` applied (`applied 1 migration(s)`) — `production.order.close`
  exists, is granted to `factory_manager`/`production_manager`, and the
  «إقفال الأمر» button renders. `db.js` on Pages is byte-identical to the local
  build. Separate from that, migration runs happen through the
  `Apply database migrations` workflow, which reports per-file `OK <file>` lines;
  read the log, don't trust the green check alone.

## Timezone trap: raw timestamptz slicing
- PostgREST returns `2026-11-23T21:41:00+00:00`. Slicing it
  (`String(at).slice(0,16)`) silently drops the offset and shows UTC —
  two hours behind Cairo — and drifts with DST.
- **Always render times through `tsAr()`** (app.js ~line 94); it does
  `new Date()` then local `getHours/getMinutes`. `dateAr()` is date-only and
  correctly appends `T00:00:00` for bare `YYYY-MM-DD`.
- Fixed on 2026-11-23 in the order log tab (`596f73e`); it was the only
  remaining raw slice after a grep for `slice(0, 16)`.

## All PARITY items closed (2026-11-23)
- Only genuinely open item was 11ج; it now has `tools/perf_check.py` wired into
  `check:all` **and** CI ("Check the bundle budget" step, installs brotli +
  builds dist first). Ceilings are per-file raw **and** brotli, plus a total
  first-load ceiling. Measured: app.js 368→70KB, db.js 33→9, index.html 37→8,
  total **87KB on the wire** vs 135KB budget.
- Verified the guard bites: appending 80KB to `dist/app.js` → FAIL, exit 1.
  Do this whenever adding a check; a check that cannot fail is decoration.
- PARITY.md's «عندنا» column was describing an older build and actively
  misleading (claimed 6 KPIs, missing late-stage alerts, a table instead of
  progress cards, "أكبر فجوة" for tabs that shipped). Rewrote those rows.
- Still NOT done, and it needs the owner: visual side-by-side with the
  reference logged in, timed perf (Lighthouse 4G, 1000-order screen, memory
  leak), and the 16 open business decisions in OPEN_BUSINESS_DECISIONS.md.
- **RESOLVED 2026-11-24**: migrations 0041–0044 applied to production by
  `apply-migrations.yml` on the merge of PR #27 (`fedcb51`). Verified from
  outside: `floor_signals` answers `42501 permission denied` for anon while a
  fake table answers `PGRST205 could not find the table` — that contrast is the
  proof the table exists, since anon is refused at schema level before any
  lookup would produce PGRST205.
- **`Workers Builds: garment-factory-system` fails on `main` too**, including on
  `261d2e9` before these changes. It is a stale Cloudflare Workers integration;
  the real deploy is Pages (`deploy` check, ~54s). Do not chase it, and do not
  let it block a merge — `mergeStateStatus` reads UNSTABLE because of it.

## Traps learned the hard way
- `preview/js/*.js` are *fragments* of one bundle — they never parse alone.
  Verify with `tools/check_js_syntax.py` or `node tools/build-static.js` then
  `node --check dist/app.js`. Never drop a `/*` into one module to "fix" it.
- SQL suites need `tools/seed_base.sql` first or they show fake regressions.
- `finish()` in the pgtap shim raises; for diagnosis remove it and commit
  instead of rollback, else you read stale `tap.results` rows from a prior run.
- Payroll: `employee_pay_terms` + `fn_pay_term` + `fn_receipt_amount` +
  `worker_payment_allocations`; worker self-service is `rpc_my_pay()`
  (`v_worker_due` is security_invoker and empty for workers).
