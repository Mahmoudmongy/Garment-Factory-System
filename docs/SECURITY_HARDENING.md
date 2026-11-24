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
