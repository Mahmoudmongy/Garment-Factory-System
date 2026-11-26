# Security Hardening Notes

## Production RPC ACL snapshot (read-only, 2026-11-24)

The audit query was run against the linked production Supabase project without writing data.

| Metric | Result |
|---|---:|
| Public-schema PostgreSQL functions | 137 |
| SECURITY DEFINER functions | 95 |
| SECURITY DEFINER functions effectively executable by anon | 91 |
| SECURITY DEFINER functions effectively executable by authenticated | 95 |
| All public functions effectively executable by anon | 133 |
| All public functions effectively executable by authenticated | 137 |
| Explicit EXECUTE ACL entries to PUBLIC | 133 |
| Explicit EXECUTE ACL entries to anon | 0 |
| Explicit EXECUTE ACL entries to authenticated | 80 |
| anon USAGE on public schema | false |
| authenticated USAGE on public schema | true |
| public-schema RPC functions | 79 |
| RPC functions without a literal fn_require call before remediation | 10 |

The 91 and 95 figures from the earlier acceptance report are reproducible **SECURITY DEFINER subsets**, not counts of all functions. PostgreSQL's effective privilege test includes privileges inherited through PUBLIC, which explains why anon had effective EXECUTE on 91 SECURITY DEFINER functions despite having no explicit anon EXECUTE grant and no USAGE on the public schema. The lack of schema USAGE blocks normal PostgREST name resolution, but relying on that alone is weaker than revoking EXECUTE. The all-functions count also includes safe C functions installed by the `pg_trgm` extension in `public`; these are not SECURITY DEFINER functions and use internal PostgreSQL argument types. The remediation tests therefore assert zero anon EXECUTE on SECURITY DEFINER functions and zero authenticated EXECUTE on internal SECURITY DEFINER helpers, while preserving the extension functions needed by database operators.

The 10 RPCs without a literal `fn_require` call were reviewed individually:

- Factory-wide/operational data reads that required explicit guards: `rpc_alerts`, `rpc_bundle_lookup`, `rpc_customer_supply_stock`, `rpc_list_workers`, and `rpc_open_work`. Migration 0061 adds explicit permission checks to these.
- Identity-scoped or self-service endpoints: `rpc_log_app_error` (requires a non-null authenticated UID), `rpc_my_pay` (uses the caller's linked employee), `rpc_my_permissions` (calls `has_permission`), `rpc_my_work` (uses the caller's linked employee), and `rpc_update_profile` (updates only `auth.uid()`).

Migration 0061 is designed to revoke schema USAGE from PUBLIC/anon, revoke default function EXECUTE from PUBLIC/anon/authenticated, grant only the RPC surface to authenticated, retain trusted backend execution for service_role, and explicitly grant the guarded helpers needed by RLS and costing. It also pins search_path on `fn_*` functions. The isolated CI SQL suite verifies the resulting ACLs and permission-denied paths. None of these changes have been applied to production.

## Temporary administrator password-reset Edge Function

Read-only inspection found `temporary-admin-password-reset` in production Supabase:

- Status: ACTIVE
- `verify_jwt`: false
- Accepts POST only (and OPTIONS for CORS).
- Checks a dedicated `ADMIN_PASSWORD_RESET_SECRET` before using the service-role key to update the fixed administrator user.
- Enforces a 12–128 character password length.
- No JWT user identity check and no rate limiting were found.

The function is not part of the repository's normal function deployment set. It was not deleted or modified because the prior administrator password-reset attempt had not been proven successful, and this remediation is prohibited from changing production services or secrets.

**Required owner action before production re-review:** once the administrator login is recovered and verified, remove this one-shot function and its dedicated secret from production, then confirm the function no longer appears in the deployed function list. Do not paste the secret into tickets, chat, logs, or source control. If the reset is still required, replace the endpoint with an authenticated, permission-checked, rate-limited admin workflow instead of leaving a secret-only unauthenticated endpoint active.

## Live production re-audit — 2026-11-26

Read-only check against the linked production project (PostgreSQL 17.12.0.000). No DDL, DML, Auth configuration, or production deployment was performed.

| Metric | Current result |
|---|---:|
| Public tables / views | 52 / 38 |
| Public functions | 145 |
| SECURITY DEFINER functions | 103 |
| SECURITY DEFINER functions effectively executable by anon | 0 |
| SECURITY DEFINER functions effectively executable by authenticated | 88 |
| Of the 88: RPCs / non-RPC helpers | 83 / 5 |
| anon USAGE on public schema | false |
| authenticated USAGE on public schema | true |

The 83 authenticated SECURITY DEFINER RPCs were checked for an authorization boundary. 77 contain `fn_require`, 7 contain `has_permission`, and 55 reference `auth.uid()` (these groups overlap); no RPC in this set lacked all three markers. This is a source-level guard inventory, not a replacement for per-role behavior tests.

The five non-RPC helpers are `fn_order_costs`, `has_permission`, `is_super_admin`, `is_super_admin_profile`, and `is_super_admin_role`. The live `fn_order_costs` body explicitly requires `account.view` or `reports.view`; the broad Advisor warning therefore does not establish an unguarded costing leak. The identity and Super Admin helpers are used by RLS policies and must not have EXECUTE revoked without moving them to a non-exposed schema, updating those policies, and testing every role.

Three tables have RLS enabled and no policies: `code_counters`, `rpc_idempotency`, and `schema_migrations`. This is default deny for API roles and is appropriate for internal bookkeeping tables.

### Current Advisor findings

- 28 unindexed foreign-key columns. No blanket indexes were added: current production data is very small (largest observed public table about 255 rows; most operational tables are empty), so there is no workload evidence for a blanket change.
- 6 `auth_rls_initplan` warnings. Candidate fix is to wrap row-independent auth lookups as `(select auth.uid())` in a new migration, then run role-by-role RLS tests.
- 2 multiple-permissive-policy warnings: `employee_pay_terms` (self-read plus payroll-view access) and `label_settings` (public-to-authenticated read plus an ALL policy). Their intended OR semantics must be preserved.
- 25 unused indexes. No index was dropped; low table activity makes the Advisor signal insufficient.
- One `pg_trgm` extension-in-public warning. No extension move was attempted because dependent indexes and schema references need a dedicated migration.
- Leaked password protection is disabled in Auth. This requires an Auth security setting change; it was not changed during this code-only review.

The Advisor's 88-function warning is a broad executable-SECURITY-DEFINER signal, not by itself proof of privilege escalation. The live ACL check found zero anon execution, and the RPC guard inventory above found an authorization boundary for all 83 RPCs. The arbitrary-UUID Super Admin helper functions remain a hardening review item because authenticated callers can invoke them directly; consider moving them to a private, non-Data-API schema while preserving policy execution.

### Performance conclusion

No indexes were added or removed because current production row counts do not support meaningful plan comparisons. Use `EXPLAIN (ANALYZE, BUFFERS)` on representative populated data before changing indexes.

The three report reads moved to `rpc_report` remove the browser's 2,000-row cap for those reports, but still return the full period in one JSON response. True page-by-page pagination remains unfinished and requires a new paginated RPC contract plus UI paging/loading behavior and parity tests. No existing report was silently switched to a semantically different query.


## Report cursor pagination — feature branch

Migration `0067_report_cursor_pagination.sql` adds `rpc_report_page` as a guarded `SECURITY DEFINER` read RPC. It accepts only the three report kinds already matched to the UI, enforces the same `reports.view` / `customer.financial.view` checks as the legacy report path, bounds page size to 1–100, validates cursor payloads, and grants execution only to `authenticated` and `service_role`. The SQL suite checks anon denial, worker denial, invalid arguments, legacy-result parity, deterministic next-page behavior, and full-period customer receipt totals. The migration remains unapplied to production until its PR is accepted and the migration workflow succeeds.


## Keyset pagination for operational lists

The PR's list pager does not use a service-role credential or bypass RLS. OB.readViewQuery calls the existing authenticated REST path with the current user's JWT; the standalone 40-paging.js module only builds allow-listed filters, search expressions, deterministic keyset cursors, and bounded page sizes (maximum 100).

Current sources are v_ui_orders, v_ui_customers, v_ui_workers, v_ui_stock, and v_ui_cash. Cash uses a composite txn_date DESC, id DESC cursor; the other lists use their unique UUID key in ascending order. No RLS policy or grant was changed for this work. Tests assert the authenticated bearer token is forwarded, and deployed smoke checks verify the separate paging asset is served. Cache invalidation remains coupled to the existing write and Realtime invalidation paths.
