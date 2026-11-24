# Project Memory Index

## Garment Factory (CMT) — `/workspace/project`
Faithful replica of a reference app: Arabic RTL, English digits, EGP. Repo
`Mahmoudmongy/Garment-Factory-System`; app = `preview/index.html` + `preview/js/*`
(fragments bundled to `preview/app.js`) + `preview/db.js`. Build
`node tools/build-static.js` → `dist/`. Deploy: Cloudflare Pages project
`garment-factory` → https://garment-factory.pages.dev. Backend Supabase/Postgres,
migrations in `supabase/migrations/` applied by `tools/apply_migrations.py`.

## Deploy & verify
- **Deploying is two steps**: push `main` (Pages deploy) *and* a migration under
  `supabase/migrations/` on `main`. A branch push deploys nothing.
- **Secrets live in GitHub Actions, not this shell.** `CLOUDFLARE_API_TOKEN`,
  `SUPABASE_DB_URL`, `DATABASE_PASSWORD` are repo secrets; referencing them here
  gives an empty value. Push to `main` and read the workflow logs instead.
- `git push` can fail on a stale remote token; reset with
  `git remote set-url origin https://x-access-token:${GITHUB_TOKEN}@github.com/Mahmoudmongy/Garment-Factory-System.git`.
- **Check a deploy actually landed by fetching the live asset**: `db.js` is served
  raw, `app.js` is built on the fly from `preview/js/`, so grep the bundle —
  `curl -s https://garment-factory.pages.dev/app.js | grep -c <IDENT>`.
  A stale cached bundle is the usual "my fix didn't work".
- **Probe REST to prove a migration reached prod**: 404 = object absent,
  401/`42501` = present but needs a session; a fake table gives `PGRST205`.
- Migrations report per-file `OK <file>`; read the log, don't trust the check.
- `Workers Builds: garment-factory-system` fails on `main` too (stale Cloudflare
  Workers integration). Judge CI by the `deploy` job only.
- Never hardcode `/workspace/project` in `tools/*.py` — it broke CI.

## App error codes travel in `details`, never parsed from text
`fn_raise` (`0001_foundation.sql`) puts the stable `E_*` code in the exception
DETAIL. Contract: the client reads `body.details` first, then `error`/`message`;
the server emits the PostgREST shape `code`/`details`/`message`/`hint`.
Recovering a code by splitting a message is a bug — messages contain em-dashes of
their own. Both layers broke this at once, which made all ~90 Arabic translations
in `ERRORS` unreachable. `tools/check_error_contract.py` (in `check:all`) guards:
client reads `details`, server emits all three fields, every raised code
translated, no duplicate keys. Duplicate keys in `ERRORS` shadow silently.

## Invariants that must not regress
- **A stage is only "done" when a `work_receipt` exists.** `v_ui_bundle_queue`
  derives `stage_done` from receipts, so any RPC that performs a stage without
  recording one silently closes every stage that depends on it. `cut` had this
  bug for the whole life of the app (`0059`). When a stage "disappears", check
  for the receipt before suspecting the dependency logic.
- **Chip pickers use `.chip-pick` / `.chip-pick-item.is-on`**, toggled in JS —
  not CSS `:has()`, which cheap Android WebViews lack. Plain `.chip` is a status
  badge and has no selected state.
- Local SQL suites run without Docker: create a scratch DB, apply
  `tools/local_supabase_shim.sql`, then every `supabase/migrations/*.sql`, then
  `tools/pgtap_shim.sql` + `tools/seed_base.sql`, then each
  `supabase/tests/*.test.sql` with the pgtap `create extension` line stripped.
  A suite that prints no `ok` lines never ran — count assertions, don't trust a
  silent pass.
- **Read-then-write balance checks need a lock.** Stock balance is a `sum()` over
  movements, so it cannot be row-locked: `fn_lock_stock` takes
  `pg_advisory_xact_lock`. Invoice amount-due uses `for update` on the invoice
  row (`rpc_create_credit_note`, `rpc_allocate_payment`). All three locks live in
  `0028_balance_locks.sql`.
- **Never edit an applied migration** — `apply_migrations.py` checksums and
  aborts with CHANGED. Add the next number. (The rebuild reused old filenames
  with new content, hence the one-off `--baseline --yes` reset, exposed as a
  manual dispatch input only.)
- **A passing guard proves nothing until you have seen it fail.** The checkers
  are source heuristics; `check_view_columns.py` silently skipped whole read
  shapes until `--self-test` was added. Do this for every new check.
- **RLS tests must `set local role authenticated`** — `psql -U postgres` is
  superuser and bypasses RLS, so the assertion passes falsely. The mirror image:
  a *permission-gated* read asserted as a low-privilege user must `reset role`
  first, or it returns 0 rows and the assertion passes for the wrong reason.
- **Don't put print geometry behind a business permission.** `label_settings`
  was readable only with `dashboard.view`, so a foreman's label sheet silently
  printed at the default 50×30 while the settings screen showed 60×40. Read =
  any authenticated session; write = `system.settings.manage`.
- **`ALTER FUNCTION … SET DEFAULT` does not exist.** Changing a default means
  `create or replace` with the whole body, kept in sync with its migration.

## Client-side allowlists fail silently
- `table(name)` throws `E_UNKNOWN_TABLE` **before any request** when the name is
  not in `TABLES`, so a screen renders "not set up yet" for a live table. This is
  how `#errors` shipped dead after `0037_app_errors` applied — no DB check,
  contract check or smoke test can see a client-side Set.
- `view()` silently **drops filter keys** outside its allowlist and returns
  unfiltered rows, so a screen "works" while showing another customer's or every
  template's data. Filters live per view in `VIEW_FILTER_COLS`. Never name a new
  map `FILTER_COLS` — that Set exists for `table()`, and a duplicate `const`
  breaks parsing while build and `check:all` both pass.
- Guards: `tools/check_table_calls.py`, `check_code_maps.py`, `static_sql_check.py`.
  Source checks were manual-only until 2026-11-23; they now run in the deploy
  workflow ("Check the source against itself").
- Read-path ≠ write-path: a screen listing rows proves the table is registered,
  not that `rpc_log_app_error` wrote anything. Check writes separately.

## Postgres/PostgREST traps
- **`function … does not exist` usually means argument mismatch**, not a missing
  function: a parameter without `default` makes the overload unresolvable when a
  client omits it. `check_ui_contract.py` checks names only and
  `test_rpc_contract.py` calls RPCs correctly, so neither catches a screen
  calling one wrongly. Call RPCs in tests the way the screen calls them.
- **Realtime delivers a change only if RLS lets the subscriber read that row.**
  Publishing `work_assignments`/`work_receipts` (gated on `production.order.view`)
  meant a worker's socket joined and then received nothing — no error, no data.
  The working pattern is a **money-free signal table** (`floor_signals`, `0044`)
  with triggers on the real tables; the client then re-reads via a
  `SECURITY DEFINER` RPC (`rpc_my_work`). Signals cannot widen access.
  Corollary: permission tests need a profile holding *only* the role under test —
  the seeded foreman also held `worker`, which made an isolation assertion pass
  for the wrong reason.
- **Timezone**: PostgREST returns `+00:00` offsets; slicing
  (`String(at).slice(0,16)`) silently shows UTC (2h behind Cairo) and drifts with
  DST. Always render via `tsAr()`; `dateAr()` is date-only and appends
  `T00:00:00` to bare `YYYY-MM-DD`.

## Dates & money
- `dd/mm/yyyy` is an **input-layer** requirement; `parseDmy(text)` returns
  `YYYY-MM-DD` or a clear error and accepts `5/3`, `05/03/2026`, `05032026`.
  `tools/check_dates.py` guards the field list.
- All user-facing errors are Arabic-only (`humanError`). Never surface a raw code
  or English detail; log raw text to the console. `app_errors` +
  `rpc_log_app_error` + the `#errors` screen record every failure; repeats
  increment a counter instead of adding rows.

## Running the checks without Docker (this sandbox has none)
No daemon at `/var/run/docker.sock`; a local Postgres 15 runs on
`127.0.0.1:5432` (`postgres`/`postgres`). `tools/run_db_tests_local.sh` needs
Docker, so replicate it:
1. create a db; 2. `tools/local_supabase_shim.sql`; 3. all
`supabase/migrations/*.sql` in order; 4. `tools/pgtap_shim.sql`;
5. `tools/seed_base.sql`; 6. each suite with
`sed '/create extension if not exists pgtap/d' f | psql -q -f -`.
Measured 2026-11-20: 13 suites, 250 assertions, all green
(`--rebuild` is required; suites assume a freshly migrated DB).
- `tools/run_concurrency_local.sh --dsn postgresql://postgres:postgres@127.0.0.1:5432/<db>`
- `python3 tools/check_ui_contract.py --db <db> --host 127.0.0.1 --port 5432`
- `PGPASSWORD=postgres python3 tools/check_view_columns.py --host 127.0.0.1 --port 5432 --db <db>`
- `tools/test_rpc_contract.py` honours `GF_PSQL_HOST`/`GF_PSQL_PORT`/`PGPASSWORD`
  and skips Docker — use it instead of `npm run test:db`.
- Alternatively shim `docker` on PATH to re-exec local `psql`.

## Guard against trusting `docs/PARITY.md`
- Phases 1–7 all read `[ ]` while the features had shipped (order tabs, costing
  breakdown, dashboard charts, payroll button, late-stage alert, dd/mm/yyyy
  inputs). It was written as a plan and never updated.
- **Don't take a `[ ]` as work to do.** Grep the function first (`ORDER_TABS`,
  `costingRows`, `barChart`, `PERIODS`). Marked `[x]` on 2026-11-23 with the
  function/line as evidence, and flagged that this was **code +
  deployed-bundle** verification, not a visual side-by-side with the reference.

## Status (2026-11-24)
- All PARITY items closed. Migrations 0041–0044 and 0054/0055 applied to prod.
- Bundle budget enforced: `tools/perf_check.py` in `check:all` and CI (per-file
  raw + brotli, plus first-load total). ~87KB on the wire vs 135KB budget.
- **The login form wants the username, not the email** (`emailFor()` appends
  `@factory.internal`; typing the full address doubles the domain and reads as
  "wrong password"). **Production login `admin` / `Aseel-2014`** (the reference app
  uses `admin` / `Aseel-2014` — same password, different user; don't confuse
  them). The browser here does reach the live site and lands logged in. Local
  preview is `PREVIEW_LOCAL_CONFIG=1` + the same pair on port 12001.
- Still needs the owner, not an agent: visual side-by-side with the reference,
  Lighthouse on throttled 4G, 1000-order screen timing, and the open business
  decisions in `OPEN_BUSINESS_DECISIONS.md`.

## Branch hygiene
- **Commit directly to `main`** — the user's explicit choice; `main` is what
  Pages deploys from. Don't open PRs unless asked.
- Splitting a tangled tree: snapshot to `/tmp/snap/`, `git checkout main --
  <files>`, re-apply one concern at a time, and assert the other concern's block
  is really gone — silent partial splits are the failure mode.

## Traps learned the hard way
- `preview/js/*.js` are *fragments* of one bundle — they never parse alone.
  Verify with `tools/check_js_syntax.py` or build then `node --check dist/app.js`.
- SQL suites need `tools/seed_base.sql` first or they show fake regressions.
- `finish()` in the pgtap shim raises; for diagnosis remove it and commit rather
  than rollback, else you read stale `tap.results` rows from a prior run.
- Cloudflare preview alias for `fix/write-layer-rpc-contracts` is
  `fix-write-layer-rpc-contract` — **no trailing s**.
- Payroll: `employee_pay_terms` + `fn_pay_term` + `fn_receipt_amount` +
  `worker_payment_allocations`; worker self-service is `rpc_my_pay()`
  (`v_worker_due` is security_invoker and empty for workers).

See `2026-11-20.md` (migration reset, RPC bugs), `2026-11-23.md` (race numbers,
barrier technique), `2026-11-24.md` (error pipeline, no-Docker test run).

## Testing & local Postgres (no Docker here)
- This box has **no Docker**, but has passwordless `sudo`. Install
  `postgresql` + `postgresql-contrib`, then `sudo pg_ctlcluster 17 main start`
  (it never autostarts — `policy-rc.d` denies it, restart by hand each session).
  `alter user postgres password 'postgres'` to use the default DSN.
- Full CI gate runs natively; see `2026-11-24.md` for the four exact commands.
  `PGPASSWORD=postgres` is required for the `--host` checkers or psql hangs on
  a prompt with an empty log. 13 suites / 250 assertions green.
- Prod deploy is automatic: push to `main` → GitHub Actions "Deploy to
  Cloudflare Pages" runs build + the whole DB gate, then publishes.
  `GH_TOKEN=$GITHUB_TOKEN gh run watch <id>` to follow it.
- **Traps in this codebase:** `meta()` reads role perms by `r.id`, so any
  `roles?select=...` must include `id` (omitting it silently gives every role
  zero permissions and breaks `is_superuser`). Nothing gates table columns —
  `check_view_columns.py` covers views only.

## Production data changes
- Direct DELETE on base tables is refused over REST (`permission denied`, 42501)
  — there is no DELETE grant/policy. Any prod data change must land as a
  migration in `supabase/migrations/`; `apply-migrations.yml` applies it on any
  push touching that path. `tools/seed_demo.sql` is demo-only, never prod.
- `profiles.id -> auth.users.id` is ON DELETE CASCADE. Delete the auth row, not
  the profile: a profile-less auth user still logs in and `meta()` returns
  `E_NO_SESSION`.
- Employee delete is blocked by `work_assignments` and `worker_payments`
  (no action); attendance and pay terms cascade. `profiles.employee_id` and
  `audit_events.employee_id` have NO FK, so check them by reading.
- `roles` for `admin` holds only 2 `role_permissions` rows in a clean DB too —
  that is the design (superuser), not missing data.
