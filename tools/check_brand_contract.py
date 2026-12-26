#!/usr/bin/env python3
"""Guard the factory name and logo contract.

The name used to be a literal in eleven places ("نظام المصنع" in the shell and
the login screen, "مصنع الملابس" in document headers), so changing it meant a
code change and a deploy. It is one database row now; this check fails if a
screen starts printing its own literal again, or if the settings screen, the
route, or the storage guard disappears.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
JS_DIR = ROOT / "preview/js"
CORE = (JS_DIR / "00-core.js").read_text(encoding="utf-8")
ROUTER = (JS_DIR / "90-router.js").read_text(encoding="utf-8")
DOC = (JS_DIR / "01-barcode-pdf.js").read_text(encoding="utf-8")
STATEMENT = (JS_DIR / "04-statement-share.js").read_text(encoding="utf-8")
SETTINGS = (JS_DIR / "37-settings.js").read_text(encoding="utf-8")
MIGRATION = (ROOT / "supabase/migrations/0127_brand_settings.sql").read_text(encoding="utf-8")
TEST = (ROOT / "supabase/tests/055_brand_settings.test.sql").read_text(encoding="utf-8")
SERVICE_WORKER = (ROOT / "preview/sw.js").read_text(encoding="utf-8")

LITERALS = ("نظام المصنع", "مصنع الملابس")
stray = []
for path in sorted(JS_DIR.glob("*.js")):
    if path.name == "00-core.js":
        continue
    text = path.read_text(encoding="utf-8")
    for literal in LITERALS:
        if literal in text:
            stray.append(f"{path.name}: {literal}")

checks = {
    "the defaults live in one place (core)": all(l in CORE for l in LITERALS),
    "no screen prints its own factory name": not stray,
    "the shell reads the name, not a literal": "brandApp()" in CORE[CORE.index("function renderShell"):CORE.index("async function signOut")],
    "the login screen uses the brand": "esc(brandApp())" in CORE[CORE.index("function renderLogin"):],
    "the mobile top bar shows the saved name": "'.topbar .t-title'" in CORE,
    "the installed app takes the factory name": "brandedManifest" in SERVICE_WORKER
        and "short_name: name" in SERVICE_WORKER,
    "the page hands the name to the service worker": "publishBrandToSw()" in CORE
        and "'factory-brand'" in CORE,
    "the brand is painted before the login screen renders": "await paintBrandFromCache(); renderLogin()" in ROUTER,
    "the login screen never asks the database while signed out": "loadBrand()" not in ROUTER[ROUTER.index("const boot = async"):ROUTER.index("renderLogin(); return;")],
    "the brand is read on every boot": "loadBrand()" in ROUTER[ROUTER.index("const boot = async"):],
    "document headers use the document name": "brandDoc()" in DOC and "brandMeta()" in DOC,
    "the statement canvas draws the uploaded logo": "BRAND_IMAGE" in STATEMENT and "drawImage(BRAND_IMAGE" in STATEMENT,
    "a settings screen exists and saves through the RPC": "pageSettings" in SETTINGS and "rpc_save_brand_settings" in SETTINGS,
    "the settings screen is routed behind its permission": "ensureScreenModule('settings')" in ROUTER and "settings: 'system.settings.manage'" in ROUTER,
    "the settings screen is served as its own module, not in the boot bundle": "37-settings.js" in (ROOT / "tools/build-static.js").read_text(encoding="utf-8"),
    "the settings screen is reachable from the sidebar": "key: 'settings'" in CORE,
    "the database refuses any logo that is not an image data URL": "data:image/(png|jpeg|webp);base64" in MIGRATION,
    "the database caps the name length": "length(btrim(factory_name)) between 2 and 60" in MIGRATION,
    "anonymous visitors may read the row (login screen)": "to anon, authenticated" in MIGRATION,
    "the test proves a script payload is refused": "javascript:alert(1)" in TEST,
}

failed = [name for name, ok in checks.items() if not ok]
for name, ok in checks.items():
    print(f"{'OK' if ok else 'FAIL'}: {name}")
if stray:
    print("  stray literals: " + "; ".join(stray), file=sys.stderr)
if failed:
    print("Brand contract failed: " + ", ".join(failed), file=sys.stderr)
    raise SystemExit(1)
print(f"OK: {len(checks)}/{len(checks)} brand checks passed")
