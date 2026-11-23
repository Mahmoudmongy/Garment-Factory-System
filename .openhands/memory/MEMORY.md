# Project Memory Index

## Garment Factory (CMT, Egypt) — `/workspace/project`
Arabic RTL PWA cloning a deployed reference app. No build step: vanilla JS in
`preview/`, served by `tools/preview_server.py` (`/api/rpc` → one `public.rpc_*`).
DB: PostgreSQL 15 via `supabase/migrations/` (0001 → 0018).

**Run/verify**
- DB tests: `./tools/run_db_tests_local.sh` — add `--keep` or the `gfspg`
  container is destroyed and follow-up psql fails.
- Concurrency: `./tools/run_concurrency_local.sh`
- Static: `python3 tools/static_sql_check.py`, `python3 tools/check_code_maps.py`,
  `python3 tools/check_route_perms.py`
- Syntax: `node --check preview/app.js`
- Local UI against local Postgres needs all three vars, or it silently talks to
  the remote project / a dead port:
  `PREVIEW_PORT=12001 PREVIEW_LOCAL_CONFIG=1 PREVIEW_DSN=postgresql://postgres:postgres@127.0.0.1:5432/gfs_v2 python3 tools/preview_server.py`
  (no `PREVIEW_LOCAL_CONFIG=1` → 401s from the real Supabase; no `PREVIEW_DSN`
  → defaults to port 55432, every `/rest/v1` call 500s).

**Shape (verify, don't assume)**: 40 tables, 25 `v_*` views, 56 `rpc_*`,
22 migrations (0001 → 0022).

**v2 semantics that bite** (each cost a real bug):
- Document status is `active|void`; `production_orders` is
  `open|completed|cancelled`. The customer screen filtered `status === 'open'`
  on invoices/payments/credit notes, which zeroed all four totals and hid every
  void button. Never blanket-replace `'open'` — orders and `#sidebar.open` need it.
- `financial_transactions` stores positive `amount` + `direction`; reads go
  through `v_ui_*` alias views. A signed-amount assumption flips every expense
  into income.
- Permissions are seeded *ahead* of their RPCs. A screen that answers
  "مش جزء من النظام المرجعي" from `NOT_IN_SYSTEM` (db.js) may just be covering a
  missing function — check `pg_proc` before believing it. `rpc_record_payment`
  was one of these; `0022` implements it (+ `rpc_void_payment`,
  `rpc_allocate_payment`, `v_ui_payments`).
- `tools/check_ui_contract.py` needs a DB literally named `gf3`;
  `tools/test_rpc_contract.py` rebuilds its own and is the authoritative suite
  (69 tests).
All 22 replay clean onto an empty DB. Migrations 0001–0021 are applied to the
live Supabase project (0020–0022 of the *v1* series landed via
`apply-migrations.yml` on the merge of PR #13). **`0022_customer_payments.sql`
is local only — it has not been applied to Supabase yet.** Verified live:
`rpc_role_templates` returns 13 roles, and
`rpc_split_bundle` / `rpc_create_invoice` answer with `E_PERM` rather than
`PGRST202` (missing function).

**CI/CD traps**:
- `Workers Builds: garment-factory-system` fails on EVERY PR with
  `Preview creation failed: Authentication error`. Confirmed on #10/#12/#13,
  all merged. Cloudflare credential issue, not code — it does NOT block merging.
  `deploy` is the check that matters.
- `create_pr` opens PRs as drafts, so `merge-async` refuses; `gh pr ready <n>` first.
- Verifying a migration landed, without credentials: `POST /rest/v1/rpc/<fn>`
  returns `PGRST202` if missing (or wrong arg names) vs `E_PERM` if it exists;
  `GET /rest/v1/<t>?select=<col>` returns `42703` if the column is absent vs
  `42501` if it exists behind RLS. Always run an unknown-column control, or the
  two errors look identical.
- The production admin password comes from the `ADMIN_PASSWORD` GitHub secret,
  which the sandbox cannot read (`gh secret list` → 403). Don't conclude the
  deploy is broken because you cannot log in.

**CI/CD**: DB password secret is `DATABASE_PASSWORD` (not `SUPABASE_DB_URL`,
which holds an https URL, not a connection string). The password needs
percent-encoding; `db.<ref>.supabase.co` is IPv6-only, so use the IPv4 pooler as
`postgres.<ref>` (`aws-1-eu-west-1` works). Migrations apply from the
`apply-migrations.yml` workflow.
**Cloudflare Pages deploys from CI now work** (token replaced 2026-11-21 with
one holding `Account → Cloudflare Pages → Edit`). Every push to `main`
publishes to `garment-factory.pages.dev`; the run summary prints the immutable
preview URL. Verify a deploy landed by grepping the served `app.js` for a
marker from the newest commit — HTTP 200 on `/` proves nothing, since a stale
build also serves 200.

**Deploy gap**: the secrets are not in the sandbox and `db.<ref>.supabase.co`
does not resolve from it, so migrations must be applied from CI.
`tools/apply_migrations.py` (`--status`, `--dry-run`) needs `psycopg`.
The deployed build reads its Supabase URL/key from `preview/config.js`, so a
`config.js` that ships an empty URL is the local-only stub, not a bug.

**Invariants**
- Balances are never stored; views aggregate ledger rows.
- Permissions have two layers and both matter: RLS (the real boundary) and
  `ROUTE_PERM` in `preview/app.js` (what the user can navigate to). A route in
  `ROUTES` with no `ROUTE_PERM` entry renders for every signed-in user —
  `tools/check_route_perms.py` fails the build on that.
- RLS has SELECT-only policies — direct writes fail even where GRANTs exist.
  Every write goes through `rpc_*` (`security definer` + `fn_require_permission`).
- Corrections are reversal rows; ledgers and `audit_log` are append-only.
- `fn_audit_row` is `security definer`, so attaching it needs no grants.
  Attached to customers, employees, production_orders, items, warehouses,
  machines, financial_accounts.

**Traps**
- `docs/ARCHITECTURE.md`, `PROJECT_STATE.md`, `docs/CHANGELOG.md` were largely
  fiction until 2026-11-20 (described tables that were never built). Trust the
  migrations and the live DB over any prose doc; re-check before citing.
- `tests/integration/` targets a dead API and has never run.

**User admin**: `0014_users_and_view_security.sql` supplies `rpc_create_profile`,
`rpc_update_profile`, `rpc_set_user_roles`, `rpc_set_user_permissions` and
`rpc_my_permissions`; the Auth user itself comes from the `admin-create-user`
edge function (`supabase/functions/`), since only the service key can create one.
So the users screen is NOT read-only anymore — earlier notes saying so are stale.

## Screen parity vs the reference app (audited 2026-11-21)
Reference `web-production-e1789.up.railway.app` is the SAME codebase, one version
ahead, so a "gap" is usually a feature it added later. Local replica runs on
port **12001** (`tools/preview_server.py`), hash routes without leading slash
(`#orders`, `#order/<uuid>`, `#customer/<uuid>` — details need UUIDs, not codes).

Confirmed gaps, verified in code (details in `2026-11-21.md`):
1. Customers list needs `إجمالي الفواتير / المدفوع / المتبقي` — blocked on
   `v_customers`, which only aggregates `order_count`/`open_order_count`.
2. ~~Order › bundles table needs المرحلة / باركود / تقسيم~~ — done, and the
   split action ships in 0022 + `007_bundle_split.test.sql`.
3. ~~Order › delivery needs the 7-column matrix~~ — done (`deliveryMatrix`).
4. Home/orders/reports/analytics rework per `docs/PARITY.md` is still open;
   that doc is the live checklist, and its plan table lags reality.

Everything else (home KPIs + late-stage alerts, orders list, order header,
audit filters, warehouse, analytics, reports, workers, supplies, machines,
users, expenses, accounts, help, import) is structurally equivalent. Offline
WRITE queueing exists in neither system despite the reference help text
promising it — matching the reference means leaving it out.

See `2026-11-20.md` for detail and the traps that cost time.

## Hard-won facts
- **The UI's write layer is broken against v2 (found 2026-11-22).** v2
  collapsed most write RPCs to `(p jsonb, p_key text)`, but `preview/app.js`
  still sends v1 named args: **26 of 56 call sites** fail with
  `function ... does not exist`. Order creation, customer/item/machine/employee/
  account/expense creation, bundle assign, stock move, cutting, delivery,
  supplies issue, and both `p_patch` updaters are all dead. Verified live over
  HTTP, not just by reading code. Fix point is `ARG_FIXUPS` in `preview/db.js`
  (already used by `rpc_submit_work`). `rpc_create_customer_return` has no
  counterpart at all.
  **Status 2026-11-22: fixed in `ARG_FIXUPS`/`NOT_IN_SYSTEM`; contract guard
  `sudo python3 tools/check_ui_contract.py --db postgres` reports all 47 RPC
  calls resolving.**
- **`rpc_create_production_order` never copies the workflow template.** It stores
  `template_id` only as a label and builds `production_order_stages` from
  `p->'stages'`. The UI sent no `p_stages`, so every order made through the UI
  had ZERO stages — no queue, no assignment, no delivery, nothing downstream.
  Fixed at the `db.js` fixup and the `#oSave` call site. Template columns are
  `stage_code`/`name_ar`/`rate`/`depends_on`, not the UI's `code`/`piece_price`.
- **`v_ui_bundle_queue` (migration 0020)** is the missing production read model:
  one row per (bundle, stage) with `deps_done`, `stage_done`,
  `open_assignment`, `current_holder`, `accepted_qty`. `v_ui_bundles` is one row
  per bundle and has no queue fields — they are different grains, so the queue
  cannot be a wider bundles view. `db.js` VIEWS maps `bundle_queue` to it.
- **Green tests were lying.** `tools/run_db_tests_local.sh` passed any suite
  whose output lacked `not ok`, so 7 suites that died on line ~8 reported
  "OK (no summary)" while running **0 assertions**. Now fails on `ERROR` and on
  an assertion count of 0. Treat "no summary" in old logs as a red flag.
  Second bug in the same script (fixed 2026-11-22): the assertion counter used
  `^(ok|not ok)$`, but psql right-pads, so lines arrive as ` ok` and the count
  was always 0 — making the "0 assertions" guard dead code. Now
  `^[[:space:]]*(ok|not ok)[[:space:]]*$`.
- **`supabase/tests/*` are v1-era and fail by design.** The v1 migrations moved
  to `supabase/legacy/migrations_v1/` but the suites were never rewritten, so
  they call `rpc_create_customer(text,text,text)` etc. A failing suite here is
  not a regression until the suites are ported.
- `pageOrderNew`'s 8 stages are the REAL default `shirt` template via `meta()`,
  not a hardcoded list (I reported otherwise once — that was wrong). The only
  bug there is `table('stage_templates')`, a v1 name.
- `pip install 'psycopg[binary]'` does not survive an environment restart; the
  preview server dies with `ModuleNotFoundError` until reinstalled.
- Cloudflare deploy workflow must gate on the credential check, or every PR
  fails: `wrangler` exits 1 when `CLOUDFLARE_API_TOKEN` is unset.
- Dialog masks need `tabIndex = -1` + `focus()` for an Escape `keydown` listener
  to fire; attaching the listener alone does nothing.
- Platform reserves ports 12000/12001; test harnesses should use 12009+.
- `gh` needs `GH_TOKEN=$GITHUB_TOKEN`; that token can push but has no Secrets scope.
- Admin login is `admin` → `admin@factory.internal` (the app appends the domain
  in `db.js:emailFor`). Created by `.github/workflows/create-admin.yml`.
- Supabase `/auth/v1/signup` REJECTS `@factory.internal` (`email_address_invalid`),
  so the first user must be made through the Admin API with the service-role key.
- No RLS policy grants insert/update on `public.profiles`; the profile row must be
  written over a direct DB connection, not from the client.
- Run locally: `printf 'SUPABASE_URL=...\nSUPABASE_PUBLISHABLE_KEY=...\nPORT=12000\n' > .env.runtime`
  then `set -a && . ./.env.runtime && set +a && node server.js`. `.env.runtime` is gitignored.

## Traps learned 2026-11-20
- `humanError()` maps a CORS/preflight failure to "السرفر مش راد", so a missing
  Edge Function is indistinguishable from a network outage. Compare `OPTIONS`
  against `/auth/v1/token` (a known-good endpoint) to tell them apart.
- User creation needs the Admin API or an Edge Function with the service-role
  key. Never from the browser, never by inserting into `auth.users` by hand.
- `formDialog` fields use `{ key, label }`, not `{ name, label }`.
- `rpc_save_stage_template` deletes and re-inserts every stage, so any partial
  save must resend the whole list including `is_final`/`is_operations`.
- Test the UI with no credentials by stubbing `window.OB` and running the real
  `app.js` under jsdom (`npm i jsdom --no-save` outside the repo).
- `Workers Builds: garment-factory-system` fails on EVERY PR with "Preview
  creation failed: Authentication error". Cloudflare credential issue, not code:
  it fails identically on unrelated branches while `deploy` passes.
- `tools/preview_server.py` needs three fixes to drive the users screen:
  array args must go through psycopg's adapter not `json.dumps` (else
  `malformed array literal`), the route is `/functions/v1/admin-create-user`
  not `/api/...`, and `set-password` is an action on that same function.
- Branch from `origin/main`, never from whatever branch is checked out — doing
  so dragged an unrelated commit into the PR and needed a rebase --onto.
- **CI: only `Workers Builds: garment-factory-system` fails, on every PR, forever**
  ("Preview creation failed: Authentication error" — Cloudflare credentials, not
  code). It fails identically on already-merged PRs #13/#14, so it is noise, not a
  gate. `deploy` and `Apply database migrations` are the real signal.
- The `apply-migrations` secret **is** configured; the workflow really applies.
  Don't assume a merge leaves the live DB stale — check the run log for `OK <file>`.
- Verify a live migration by calling the new RPC with `apikey`+`Bearer` of the
  publishable key and no session. A missing function returns `PGRST202`; a
  present one returns a domain error (`E_PERM`, `E_BUNDLE_NOT_FOUND`). That
  distinction is the fastest "did it land" test.
- Cloudflare Pages serves the SPA fallback for any unknown path: a deleted asset
  returns **200 + index.html**, not 404. Compare byte size against `/` before
  concluding a file is still deployed.

## Merged 2026-11-22
- PR #15 (`worker-queue-and-pay-basis`) → `main` as `da9ba88`. Migration `0026`
  applied to the live project; `rpc_my_work`, `rpc_claim_work`, `rpc_submit_work`,
  `rpc_set_pay_terms`, `rpc_scan_bundle` all confirmed live. Cloudflare deployed;
  live bundle is `?v=56` / SW `v7`.

## UI conventions (learned the hard way)
- All colours come from `:root` tokens in `preview/index.html` (30 of them).
  Never hardcode hex in `app.js` — `npm run check:colours` fails the build.
  Only `printDoc`/`barcodeSVG`/`qrSVG` may use literals (separate print window,
  no access to CSS vars).
- Screens are plain functions in `preview/app.js` mapped in `ROUTES`; every one
  must call `pageHead(...)`. `npm run check:screens` enforces title, balanced
  tags, and a handler for every interactive element.
- `npm run check:all` = sql → code maps → route perms → colours → screens.
- **Layout rule from the reference (Railway app):** every table/section sits in
  a `.card` with `padding:24px` (16px mobile) and its title lives *inside* the
  card in a `.card-head` row — never as a loose `<h2>` above it.
  `.tbl-wrap` is itself a card surface, and `.card .tbl-wrap` cancels that box so
  cards never nest. `foldHeadings()` (after each `route()`) moves any loose
  `<h2>` + following `<p class="hint">` into the next card's `.card-head`.
  Never put `.num` on `<th>` (inline-block breaks table-cell layout → white
  gaps); header cells use `th-num`. Narrow pages (`#foreman`, `#help`) use
  `.help-col{max-width:48rem}`.

Reference parity facts (verified 2026-11-20):
- Reference uses **buttons, not selects**, for period/report pickers.
- All create modals are **576px wide**.
- Escape must be handled on `document` — a focused `<select>` swallows the key
  and leaves modals stuck open.
- `npm run check:all` = static SQL, code maps, route perms, colours, screen
  completeness. `check_screens.py` flags any element id with no handler.

## Reference app — reverse engineered (2026-11-20)
- It is **Next.js + Supabase**, not a SPA. Logic lives in per-route chunks at
  `/_next/static/chunks/app/(app)/<route>/page-*.js`. Harvest with Playwright
  (`/tmp/re/harvest.py`), not curl — the manifest is truncated.
- Reference writes ONLY through RPCs (helper minified `f4`), always with a
  `p_key` idempotency token. 31 RPCs, 47 permission keys.
- Supabase project `kqncdxftytfxyoettusa`; anon key is in the bundle but tables
  are RLS-locked — use the browser session bearer token to read.
- Formulas confirmed live: `total_cost = materials + wages + shipping +
  direct_expenses + overhead`; `expected_revenue = ordered * unit_price`;
  `cost_per_piece = total_cost / finished` (null when 0).
- Server enforces a 400-day cap on `rpc_report`/`rpc_analytics`.
- Full spec + gap analysis: `docs/REVERSE_ENGINEERING.md`.

See `2026-11-20.md` for method and evidence.

## Visual parity with the reference app
The reference is a Next.js + Tailwind app; our replica is vanilla JS, so
class names differ but computed styles must match. Compare with Playwright
`getComputedStyle` dumps, never by eye — see `2026-11-22.md`.
Reference routes are real paths (`/customers`, `/admin/audit`); `/users`,
`/import`, `/audit` are 404s. Ours are hash routes (`#customers`).
Measured: aside 256px, nav links 16px/40px tall/`0 12px`/r6, active link is
filled `#0f5c50` with white text, main max-width 1152px pad `32px 24px 40px`,
h1 28px, card pad 16px. Body font is Times New Roman serif on `#f6f4ef`.

## Running it locally (no Docker in this sandbox)
No Docker socket. Install PostgreSQL 17 via apt, `sudo pg_ctlcluster 17 main start`,
then apply `tools/local_supabase_shim.sql` → `supabase/migrations/*.sql` →
`tools/pgtap_shim.sql` → `tools/seed_base.sql` (→ `tools/seed_demo.sql`).
Serve the UI with `PREVIEW_LOCAL_CONFIG=1 PREVIEW_DSN=postgresql://postgres:postgres@127.0.0.1:5432/gf3 python3 tools/preview_server.py`
on **port 12001**. `PREVIEW_LOCAL_CONFIG=1` is mandatory — without it the local
auth route is absent and login hangs, which looks like a broken app.

## Test coverage gap
`supabase/tests/` is empty. The ten suites in `supabase/legacy/tests_v1/` target
the pre-rebuild schema (`rpc_create_customer(text,text,text)` vs current
`(jsonb,text)`) and all fail — expected, not a regression. The current write
layer has no automated regression coverage.

## CI
`npm run check:all` is the static gate. Verify in a **fresh clone of the pushed
branch** — an uncommitted local fix once made it pass locally and fail on push.
`Workers Builds` fails with a Cloudflare auth error (account issue, not code).

## Testing (PR #16)
- SQL behaviour suites: `python3 tools/run_sql_tests.py --dsn <url> --rebuild`
  (90 assertions). Always `--rebuild`: the RPC contract test mutates the DB.
- `gh` is unauthenticated here; use `curl` + `$GITHUB_TOKEN` for GitHub API.
- To debug CI-only DB failures, put a fake `docker` on PATH that forwards
  `docker exec ... psql` to local psql and replay the workflow order.
