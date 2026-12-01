#!/usr/bin/env python3
"""Smoke test for a DEPLOYED instance: checks the server and the Supabase project behind it.

    python3 tools/smoke_test.py https://your-app.up.railway.app

Verifies, in order:
  1. /healthz answers ok
  2. /config.js serves a URL and a publishable key (never a service_role key)
  3. the app shell and db.js are served
  4. Supabase Auth is reachable and rejects a bad login
  5. the schema is present (permissions table readable with the publishable key)

Exit code 0 means every check passed. No credentials beyond the publishable key
are needed — the key is read from the deployed /config.js, which is public by design.
"""

import argparse
import json
import re
import sys
import time
import urllib.error
import urllib.request

TIMEOUT = 20

# Cloudflare بيفضل يرجّع 522 لحوالي نصف دقيقة بعد النشر لحد ما المسار الجديد
# ينتشر على الـ edge. الفحص كان بيحاول مرة واحدة، فالنشر السليم كان بيطلع أحمر.
# الأكواد دي معناها "المسار لسه مش جاهز" مش "الموقع واقع"، فبتستاهل إعادة محاولة.
TRANSIENT = {0, 408, 429, 500, 502, 503, 504, 520, 521, 522, 523, 524}
# A newly-created workers.dev hostname can briefly return 404 while its route propagates.
# Retry this only for the first readiness asset; later 404s indicate genuinely missing files.
RETRIES = 6
BACKOFF = 5.0

# Cloudflare بيحجب User-Agent بتاع Python (بيرجع 403)، فالفحص بيبان فاشل
# والموقع سليم. الهيدر ده بيخلّي الطلب يبان زي متصفح عادي.
UA = "Mozilla/5.0 (compatible; garment-factory-smoke-test/1.0)"


def _attempt(url, data=None, headers=None, method=None):
    hdrs = {"User-Agent": UA}
    hdrs.update(headers or {})
    req = urllib.request.Request(url, data=data, method=method, headers=hdrs)
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as res:
            return res.status, res.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode("utf-8", "replace")
    except urllib.error.URLError as exc:
        return 0, str(exc.reason)


def _with_retry(url, data=None, headers=None, method=None, retry_404=False):
    """Retries only the statuses that mean "not ready yet", never a real answer."""
    status, body = _attempt(url, data, headers, method)
    for n in range(RETRIES):
        if status not in TRANSIENT and not (retry_404 and status == 404):
            return status, body
        wait = BACKOFF * (n + 1)
        print(f"        retry {n + 1}/{RETRIES} in {wait:.0f}s — {url} returned {status or 'no response'}")
        time.sleep(wait)
        status, body = _attempt(url, data, headers, method)
    return status, body


def get(url, headers=None, retry_404=False):
    return _with_retry(url, headers=headers, retry_404=retry_404)


def post(url, payload, headers=None):
    hdrs = {"Content-Type": "application/json"}
    hdrs.update(headers or {})
    return _with_retry(url, data=json.dumps(payload).encode(), headers=hdrs, method="POST")


def main():
    parser = argparse.ArgumentParser(description="Smoke test a deployed Garment Factory Worker.")
    parser.add_argument("base_url")
    parser.add_argument("--static-only", action="store_true",
                        help="verify static assets and require an empty Supabase config")
    parser.add_argument("--expected-supabase-url",
                        help="require the deployed config to target this exact Supabase URL")
    args = parser.parse_args()
    base = args.base_url.rstrip("/")

    failures = []

    def check(name, ok, detail=""):
        print(("  PASS  " if ok else "  FAIL  ") + name + (("  — " + detail) if detail and not ok else ""))
        if not ok:
            failures.append(name)

    print(f"smoke test: {base}\n")

    status, body = get(base + "/healthz", retry_404=True)
    health_ok = status == 200 and body.strip() == "ok"
    check("/healthz returns ok", health_ok, f"status={status}")
    if not health_ok:
        print("\nWorker is not ready: stopping smoke checks before reporting secondary 404s.")
        return 1

    # The service worker is what makes the app open offline. If it 404s the
    # browser silently degrades to online-only, so check it explicitly.
    # Static assets may reach the edge a few seconds after the first ready route.
    status, sw = get(base + "/sw.js", retry_404=True)
    check("/sw.js is served", status == 200, f"status={status}")
    if status == 200:
        check("/sw.js never caches cross-origin API calls",
              "url.origin !== self.location.origin" in sw,
              "missing the same-origin guard")
        check("/sw.js ignores query strings when caching",
              "pathname" in sw and "keyOf" in sw,
              "cache key must drop ?v= or offline lookups miss")
        check("/sw.js precaches the table/photo stylesheet",
              "/interaction-tables.css" in sw,
              "the UI stylesheet must be available to the offline shell")

    status, config = get(base + "/config.js", retry_404=True)
    ok = status == 200
    check("/config.js is served", ok, f"status={status}")
    if ok:
        url_m = re.search(r'OB_SUPABASE_URL\\s*=\\s*"([^"]*)"', config)
        key_m = re.search(r'OB_SUPABASE_KEY\\s*=\\s*"([^"]*)"', config)
        sb_url = url_m.group(1) if url_m else ""
        sb_key = key_m.group(1) if key_m else ""
        if args.static_only:
            check("/config.js declares empty Supabase URL and key",
                  bool(url_m) and bool(key_m) and not sb_url and not sb_key)
        else:
            check("/config.js has a Supabase URL", bool(sb_url))
            check("/config.js has a key", bool(sb_key))
            check("/config.js never ships a service_role/secret key",
                  "service_role" not in config and not sb_key.startswith("sb_secret_"))
            if args.expected_supabase_url:
                check("/config.js targets the expected Supabase project",
                      sb_url == args.expected_supabase_url.rstrip("/"))
            elif sb_url == "https://xfttxitgwqvqztssbxra.supabase.co":
                check("Preview must not target Production Supabase", False,
                      "production URL detected without an explicit production expectation")
            if key_m and sb_key.startswith("eyJ"):
                try:
                    import base64
                    payload = sb_key.split(".")[1]
                    payload += "=" * (-len(payload) % 4)
                    role = json.loads(base64.urlsafe_b64decode(payload)).get("role")
                    check("shipped key is not service_role", role != "service_role", f"role={role}")
                except Exception:
                    pass
    else:
        sb_url = sb_key = ""

    def get_asset(url, retry_404=False):
        """Read body and MIME type; optionally wait for a just-uploaded asset to reach the edge."""
        for attempt in range(RETRIES + 1):
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            try:
                with urllib.request.urlopen(req, timeout=TIMEOUT) as res:
                    return res.status, res.read().decode("utf-8", "replace"), res.headers.get_content_type()
            except urllib.error.HTTPError as exc:
                status, body, content_type = exc.code, exc.read().decode("utf-8", "replace"), exc.headers.get_content_type()
            except urllib.error.URLError as exc:
                status, body, content_type = 0, str(exc.reason), ""
            if status not in TRANSIENT and not (retry_404 and status == 404):
                return status, body, content_type
            if attempt < RETRIES:
                wait = BACKOFF * (attempt + 1)
                print(f"        retry {attempt + 1}/{RETRIES} in {wait:.0f}s — {url} returned {status or 'no response'}")
                time.sleep(wait)
        return status, body, content_type

    # Verify the deployed PWA manifest and both raster icons, not just the local build.
    status, manifest_body, manifest_type = get_asset(base + "/manifest.json", retry_404=True)
    check("/manifest.json is served", status == 200 and manifest_type == "application/json",
          f"status={status} content-type={manifest_type}")
    if status == 200:
        try:
            manifest = json.loads(manifest_body)
            required_icons = {"192x192": "/icons/app-192.png", "512x512": "/icons/app-512.png"}
            for size, icon_url in required_icons.items():
                icon = next((item for item in manifest.get("icons", [])
                             if item.get("sizes") == size and item.get("src") == icon_url
                             and item.get("type") == "image/png"), None)
                check(f"manifest declares {size} PNG icon", icon is not None)
                if icon:
                    icon_status, icon_body, icon_type = get_asset(base + icon_url, retry_404=True)
                    check(f"{icon_url} is served as PNG",
                          icon_status == 200 and icon_type == "image/png" and len(icon_body) > 100,
                          f"status={icon_status} content-type={icon_type}")
        except (ValueError, TypeError) as exc:
            check("/manifest.json is valid JSON", False, str(exc))

    assets = [
        ("/", "text/html", ('id="app"', 'src="/app.js', 'src="/js/40-paging.js')),
        ("/app.js", "javascript", ("const $ =", "boot();")),
        ("/db.js", "javascript", ("window.OB = {", "OB_SUPABASE_URL")),
        ("/js/30-reports.js", "javascript", ("async function pageReports", "reportRows")),
        ("/js/40-paging.js", "javascript", ("const viewPage", "viewAllPages")),
        ("/interaction-tables.css", "text/css", (".photo-preview-mask", ".model-photo-thumb", ".rtable")),
    ]
    for asset, expected_type, markers in assets:
        status, body, content_type = get_asset(base + asset)
        check(f"{asset} is served", status == 200, f"status={status}")
        if status != 200:
            continue
        type_ok = content_type == expected_type if expected_type in ("text/html", "text/css") else "javascript" in content_type
        check(f"{asset} has the expected content type", type_ok, f"content-type={content_type}")
        if expected_type != "text/html":
            check(f"{asset} is not an HTML fallback", not body.lstrip().lower().startswith("<!doctype html"))
        for marker in markers:
            check(f"{asset} contains {marker}", marker in body)

    if sb_url and sb_key:
        status, body = post(
            sb_url + "/auth/v1/token?grant_type=password",
            {"email": "smoke-test-does-not-exist@factory.internal", "password": "wrong-password-xyz"},
            {"apikey": sb_key},
        )
        check("Supabase Auth rejects a bad login", status in (400, 401, 422), f"status={status}")

        status, body = get(
            sb_url + "/rest/v1/permissions?select=code&limit=1",
            {"apikey": sb_key, "Authorization": "Bearer " + sb_key},
        )
        schema_ok = status in (200, 206) or (status in (401, 403) and "does not exist" not in body)
        check("schema is deployed (permissions table exists)", schema_ok,
              f"status={status} {body[:120]}")
        if status in (401, 403):
            print("        note: anon read denied by RLS — expected if policies require a session")

    print()
    if failures:
        print(f"FAILED: {len(failures)} check(s) — {', '.join(failures)}")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
