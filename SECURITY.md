# Security policy

## Secrets
- Never commit passwords, access tokens, private keys, database URLs containing credentials, or agent memory.
- Store deployment credentials only in GitHub Actions secrets or the relevant provider's secret store.
- The browser may contain only the Supabase publishable key. Never expose a service-role, secret, or database credential in browser assets.
- Do not use a fallback/default password for administrator provisioning. The manual bootstrap workflow requires an explicit `ADMIN_PASSWORD` secret of at least 12 characters.

## Suspected exposure
Treat any credential that appeared in a public commit as compromised, even after the file is deleted from the current branch:
1. Rotate/revoke the exposed credential at its issuing provider.
2. Update the corresponding GitHub Actions secret or provider secret.
3. Verify the application and deployment with the replacement credential.
4. Coordinate Git history rewriting separately; force-pushing rewritten history can invalidate open branches and existing clones.

## Reporting
Report suspected vulnerabilities privately to the repository owner. Do not open public issues containing credential values or exploit details.
