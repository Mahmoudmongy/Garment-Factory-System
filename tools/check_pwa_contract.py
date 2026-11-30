#!/usr/bin/env python3
"""Guard the installability contract for the shipped PWA shell."""
import json
import pathlib
import re
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PREVIEW = ROOT / "preview"
manifest = json.loads((PREVIEW / "manifest.json").read_text(encoding="utf-8"))
problems = []

if manifest.get("start_url") != "/" or manifest.get("scope") != "/" or manifest.get("display") != "standalone":
    problems.append("manifest must define root start_url/scope and standalone display")

required_icons = {192: "/icons/app-192.png", 512: "/icons/app-512.png"}
icons = {icon.get("sizes"): icon for icon in manifest.get("icons", [])}
for size, url in required_icons.items():
    icon = icons.get(f"{size}x{size}")
    if not icon or icon.get("src") != url or icon.get("type") != "image/png":
        problems.append(f"manifest is missing the {size}x{size} PNG install icon")
        continue
    path = PREVIEW / url.lstrip("/")
    if not path.is_file():
        problems.append(f"missing icon asset: {url}")
        continue
    data = path.read_bytes()
    if data[:8] != b"\\x89PNG\\r\\n\\x1a\\n":
        problems.append(f"icon is not a PNG: {url}")
    elif len(data) < 24 or struct.unpack(">II", data[16:24]) != (size, size):
        problems.append(f"icon dimensions do not match {size}x{size}: {url}")

sw = (PREVIEW / "sw.js").read_text(encoding="utf-8")
match = re.search(r"const PRECACHE = \\[(.*?)\\];", sw, re.S)
precache = set(re.findall(r"'([^']+)'", match.group(1))) if match else set()
for url in [*required_icons.values(), "/js/25-accounts.js", "/js/26-expenses.js"]:
    if url not in precache:
        problems.append(f"service worker does not precache {url}")

index = (PREVIEW / "index.html").read_text(encoding="utf-8")
for snippet in ('rel="manifest"', 'rel="apple-touch-icon"', "serviceWorker.register('/sw.js')"):
    if snippet not in index:
        problems.append(f"index.html is missing PWA setup: {snippet}")

build = (ROOT / "tools" / "build-static.js").read_text(encoding="utf-8")
for path in ["manifest.json", "icons/app-192.png", "icons/app-512.png"]:
    if path not in build:
        problems.append(f"static build does not version/include {path}")

if problems:
    print("PWA installability contract failed:")
    for problem in problems:
        print(" - " + problem)
    sys.exit(1)

print("PWA installability contract OK — 192/512 PNG icons, precache, manifest and SW registration")
