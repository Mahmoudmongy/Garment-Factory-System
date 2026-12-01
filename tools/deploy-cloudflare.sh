#!/usr/bin/env bash
# Manual deployment is Preview-only. Production is deployed exclusively by
# GitHub Actions after approval through the protected production Environment.
#
# Preview:
#   BUILD_TARGET=preview SUPABASE_PRODUCTION_PUBLISHABLE_KEY=<production-publishable-key> \
#     bash tools/deploy-cloudflare.sh

set -euo pipefail

PRODUCTION_REF="xfttxitgwqvqztssbxra"
WORKER="garment-factory-system-preview"
SUBDOMAIN="msfactory"
API="https://api.cloudflare.com/client/v4"

if [[ "$BUILD_TARGET" != "preview" ]]; then
  echo "Set BUILD_TARGET=preview. This script cannot deploy Production." >&2
  exit 1
fi
if [[ -z "$SUPABASE_PRODUCTION_PUBLISHABLE_KEY" ]]; then
  echo "SUPABASE_PRODUCTION_PUBLISHABLE_KEY is required for the Production-backed Preview." >&2
  exit 1
fi
if [[ -z "$CLOUDFLARE_API_TOKEN" || -z "$CLOUDFLARE_ACCOUNT_ID" ]]; then
  echo "CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID are required." >&2
  exit 1
fi

export SUPABASE_URL="https://$PRODUCTION_REF.supabase.co"
export SUPABASE_PUBLISHABLE_KEY="$SUPABASE_PRODUCTION_PUBLISHABLE_KEY"

echo "== Verify Workers API access =="
curl -fsS "$API/accounts/$CLOUDFLARE_ACCOUNT_ID/workers/scripts" \
  -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d.get("success"), d.get("errors"); print("Workers API reachable")'

echo "== Build Production-backed Preview assets =="
npm ci
npm run build
python3 tools/check_preview_config.py
bash -n tools/deploy-cloudflare.sh

echo "== Validate Wrangler configuration =="
npx --yes wrangler@4.166.0 deploy --dry-run --config wrangler.jsonc --name "$WORKER"

echo "== Deploy Preview Worker and Static Assets =="
npx --yes wrangler@4.166.0 deploy --config wrangler.jsonc --name "$WORKER"

URL="https://$WORKER.$SUBDOMAIN.workers.dev"
echo
echo "== Verify deployed Preview and Production Supabase connectivity =="
sleep 10
python3 tools/smoke_test.py "$URL" --expected-supabase-url "$SUPABASE_URL"

echo
echo "Preview URL: $URL"
echo "Supabase target: Garment Factory Production ($PRODUCTION_REF)"
