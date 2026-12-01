#!/usr/bin/env bash
# Manual deployment for the Garment Factory System.
# BUILD_TARGET is mandatory so a Preview build can never be deployed to gfs by accident.
#
# Preview (static-only until a dedicated Testing project is configured):
#   BUILD_TARGET=preview bash tools/deploy-cloudflare.sh
#
# Preview with Testing:
#   BUILD_TARGET=preview SUPABASE_TEST_PROJECT_REF=<20-char-ref> \
#     SUPABASE_TEST_PUBLISHABLE_KEY=<testing-publishable-key> \
#     bash tools/deploy-cloudflare.sh
#
# Production (only after explicit user approval):
#   BUILD_TARGET=production SUPABASE_PRODUCTION_PUBLISHABLE_KEY=<production-key> \
#     bash tools/deploy-cloudflare.sh

set -euo pipefail

TARGET="\${BUILD_TARGET:-}"
PRODUCTION_REF="xfttxitgwqvqztssbxra"
SUBDOMAIN="\${CF_WORKERS_SUBDOMAIN:-msfactory}"

if [[ "$TARGET" != "preview" && "$TARGET" != "production" ]]; then
  echo "BUILD_TARGET must be set explicitly to preview or production." >&2
  exit 1
fi

if [[ "$TARGET" == "production" ]]; then
  WORKER="\${CF_WORKER_NAME:-gfs}"
  if [[ "$WORKER" != "gfs" ]]; then
    echo "Production target is restricted to the canonical Worker gfs." >&2
    exit 1
  fi
  if [[ -z "\${SUPABASE_PRODUCTION_PUBLISHABLE_KEY:-}" ]]; then
    echo "SUPABASE_PRODUCTION_PUBLISHABLE_KEY is required for a Production build." >&2
    exit 1
  fi
  export SUPABASE_URL="https://\${PRODUCTION_REF}.supabase.co"
  export SUPABASE_PUBLISHABLE_KEY="$SUPABASE_PRODUCTION_PUBLISHABLE_KEY"
  EXPECTED_SUPABASE_URL="$SUPABASE_URL"
  STATIC_ONLY=false
else
  WORKER="\${CF_WORKER_NAME:-garment-factory-system-preview}"
  if [[ "$WORKER" != "garment-factory-system-preview" ]]; then
    echo "Preview target is restricted to garment-factory-system-preview." >&2
    exit 1
  fi

  TEST_REF="\${SUPABASE_TEST_PROJECT_REF:-}"
  TEST_KEY="\${SUPABASE_TEST_PUBLISHABLE_KEY:-}"
  if [[ -z "$TEST_REF" && -z "$TEST_KEY" ]]; then
    export SUPABASE_URL=""
    export SUPABASE_PUBLISHABLE_KEY=""
    unset SUPABASE_TEST_PROJECT_REF || true
    STATIC_ONLY=true
  else
    if [[ -z "$TEST_REF" || -z "$TEST_KEY" ]]; then
      echo "Set both SUPABASE_TEST_PROJECT_REF and SUPABASE_TEST_PUBLISHABLE_KEY, or leave both unset." >&2
      exit 1
    fi
    if [[ ! "$TEST_REF" =~ ^[a-z0-9]{20}$ ]] || [[ "$TEST_REF" == "$PRODUCTION_REF" ]]; then
      echo "Preview requires a valid Testing project ref different from Production." >&2
      exit 1
    fi
    export SUPABASE_URL="https://\${TEST_REF}.supabase.co"
    export SUPABASE_PUBLISHABLE_KEY="$TEST_KEY"
    export SUPABASE_TEST_PROJECT_REF="$TEST_REF"
    EXPECTED_SUPABASE_URL="$SUPABASE_URL"
    STATIC_ONLY=false
  fi
fi

export BUILD_TARGET="$TARGET"
export CF_WORKER_NAME="$WORKER"
API="https://api.cloudflare.com/client/v4"

if [[ -z "\${CLOUDFLARE_API_TOKEN:-}" ]]; then
  echo "CLOUDFLARE_API_TOKEN is required." >&2
  exit 1
fi
if [[ -z "\${CLOUDFLARE_ACCOUNT_ID:-}" ]]; then
  echo "CLOUDFLARE_ACCOUNT_ID is required." >&2
  exit 1
fi

echo "== Verify Workers API access =="
curl -fsS "$API/accounts/$CLOUDFLARE_ACCOUNT_ID/workers/scripts" \
  -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d.get("success"), d.get("errors"); print("Workers API reachable")'

echo "== Build $TARGET assets for $WORKER =="
npm ci
npm run build
python3 tools/check_preview_config.py
bash -n tools/deploy-cloudflare.sh

echo "== Validate Wrangler configuration =="
npx --yes wrangler@4.166.0 deploy --dry-run --config wrangler.jsonc --name "$WORKER"

echo "== Deploy Worker and Static Assets =="
npx --yes wrangler@4.166.0 deploy --config wrangler.jsonc --name "$WORKER"

URL="https://$WORKER.$SUBDOMAIN.workers.dev"
echo
echo "== Verify deployed Worker =="
sleep 10
if [[ "$STATIC_ONLY" == "true" ]]; then
  python3 tools/smoke_test.py "$URL" --static-only
  echo "Supabase target: disabled (static-only Preview)"
else
  python3 tools/smoke_test.py "$URL" --expected-supabase-url "$EXPECTED_SUPABASE_URL"
  if [[ "$TARGET" == "production" ]]; then
    echo "Supabase target: Garment Factory Production"
  else
    echo "Supabase target: dedicated Testing project"
  fi
fi

echo
echo "URL: $URL"
