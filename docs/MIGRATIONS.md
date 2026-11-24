# Migration Sources and Deployment Rules

## Production snapshot verified on 2026-11-24

- Repository `main` contains 60 SQL migration files, ending at `0060_customer_is_active.sql`.
- `public.schema_migrations` is an application-owned tracking table with columns `filename`, `checksum`, and `applied_at`. It contained 60 rows; the latest row was `0060_customer_is_active.sql`, applied at 2026-11-24 16:35:20 UTC.
- The Supabase CLI history schema/table `supabase_migrations.schema_migrations` was not present in this project at the time of inspection. The Supabase migration-list API consequently returned an empty list. That empty CLI history is not evidence that the SQL files were not applied.
- The source of truth for this project is the ordered SQL files in `supabase/migrations/` plus the application's `public.schema_migrations` tracking records. These two must be compared by filename and checksum during every release.

## Acceptance remediation branch

This branch adds:

- `0061_rpc_execution_hardening.sql`
- `0062_customer_garment_returns.sql`

They are **not applied to production**. The GitHub Actions SQL runner rebuilds an isolated PostgreSQL database from the repository migrations and is the first validation gate for these files. The PR must remain unmerged until the SQL suite, behaviour suites, UI/database contract checks and build all pass.

## Release rule

Do not apply the new migrations manually to production from the SQL editor. After owner review and PR approval, use the repository's approved migration deployment workflow. The release must record the exact commit and migration filenames/checksums. Do not mix Supabase CLI history initialization with the existing custom tracking table without a separately reviewed migration-history plan.
