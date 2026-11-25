#!/usr/bin/env bash
# نشر التطبيق على Cloudflare Workers + Static Assets.
#
#   export CLOUDFLARE_API_TOKEN=...
#   export CLOUDFLARE_ACCOUNT_ID=...
#   bash tools/deploy-cloudflare.sh
#
# التوكن يحتاج Account -> Workers Scripts -> Edit.

set -euo pipefail

WORKER="${CF_WORKER_NAME:-garment-factory-system}"
SUBDOMAIN="${CF_WORKERS_SUBDOMAIN:-msfactory}"
API="https://api.cloudflare.com/client/v4"

if [ -z "${CLOUDFLARE_API_TOKEN:-}" ]; then
  echo "CLOUDFLARE_API_TOKEN مش متحدد." >&2
  echo "أنشئ API Token بصلاحية Account -> Workers Scripts -> Edit." >&2
  exit 1
fi

if [ -z "${CLOUDFLARE_ACCOUNT_ID:-}" ]; then
  echo "CLOUDFLARE_ACCOUNT_ID مش متحدد. استخدم Account ID الظاهر في لوحة Cloudflare." >&2
  exit 1
fi

echo "== التحقق من التوكن وصلاحية Workers =="
curl -fsS "$API/accounts/$CLOUDFLARE_ACCOUNT_ID/workers/scripts" \
  -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d.get("success"), d.get("errors"); print("   Workers API متاح")'

echo "== بناء dist/ =="
npm ci
npm run build

echo "== فحص إعداد Wrangler قبل الرفع =="
npx --yes wrangler@4.166.0 deploy --dry-run --config wrangler.jsonc --name "$WORKER"

echo "== نشر Worker + Static Assets =="
npx --yes wrangler@4.166.0 deploy --config wrangler.jsonc --name "$WORKER"

URL="https://$WORKER.$SUBDOMAIN.workers.dev"
echo
echo "== فحص النسخة المنشورة =="
python3 tools/smoke_test.py "$URL"
echo
echo "الرابط: $URL"
