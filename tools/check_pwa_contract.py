#!/usr/bin/env python3
"""Guard the installability contract for the shipped PWA shell."""
import json
import pathlib
import re
import struct
import sys
import zlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
PREVIEW = ROOT / "preview"
manifest = json.loads((PREVIEW / "manifest.json").read_text(encoding="utf-8"))
problems = []


def validate_png(data, expected_size):
    """Validate PNG chunk CRCs and decode the complete compressed image stream."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("invalid PNG signature")
    offset = 8
    idat = bytearray()
    width = height = None
    saw_iend = False
    while offset + 12 <= len(data):
        length = struct.unpack(">I", data[offset:offset + 4])[0]
        chunk_type = data[offset + 4:offset + 8]
        end = offset + 12 + length
        if end > len(data):
            raise ValueError("truncated PNG chunk")
        chunk_data = data[offset + 8:offset + 8 + length]
        expected_crc = struct.unpack(">I", data[offset + 8 + length:end])[0]
        actual_crc = zlib.crc32(chunk_type + chunk_data) & 0xffffffff
        if actual_crc != expected_crc:
            raise ValueError("PNG chunk CRC mismatch")
        if chunk_type == b"IHDR":
            if length != 13:
                raise ValueError("invalid IHDR length")
            width, height = struct.unpack(">II", chunk_data[:8])
        elif chunk_type == b"IDAT":
            idat.extend(chunk_data)
        elif chunk_type == b"IEND":
            if length != 0:
                raise ValueError("invalid IEND")
            saw_iend = True
            offset = end
            break
        offset = end
    if not saw_iend or offset != len(data):
        raise ValueError("missing IEND or trailing PNG bytes")
    if (width, height) != (expected_size, expected_size):
        raise ValueError(f"decoded dimensions are {width}x{height}")
    if not idat:
        raise ValueError("PNG has no IDAT data")
    zlib.decompress(bytes(idat))


if not manifest.get("name") or not manifest.get("short_name"):
    problems.append("manifest must define name and short_name")
if manifest.get("id") != "/" or manifest.get("start_url") != "/" or manifest.get("scope") != "/" or manifest.get("display") != "standalone":
    problems.append("manifest must define stable root id/start_url/scope and standalone display")
if manifest.get("prefer_related_applications", False) is not False:
    problems.append("prefer_related_applications must be false or absent")

required_icons = {192: "/icons/app-192.png", 512: "/icons/app-512.png"}
manifest_icons = manifest.get("icons", [])
icons = {icon.get("sizes"): icon for icon in manifest_icons}
for icon in manifest_icons:
    src = icon.get("src", "")
    if not src.startswith("/") or src.startswith("//") or icon.get("type") != "image/png":
        problems.append(f"icon must use a same-origin PNG URL, not a data/external source: {src!r}")

for size, url in required_icons.items():
    icon = icons.get(f"{size}x{size}")
    if not icon or icon.get("src") != url or icon.get("type") != "image/png" or "any" not in icon.get("purpose", "any").split():
        problems.append(f"manifest is missing the {size}x{size} PNG install icon with purpose any")
        continue
    path = PREVIEW / url.lstrip("/")
    if not path.is_file():
        problems.append(f"missing icon asset: {url}")
        continue
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        problems.append(f"icon is not a PNG: {url}")
    elif len(data) < 24 or struct.unpack(">II", data[16:24]) != (size, size):
        problems.append(f"icon dimensions do not match {size}x{size}: {url}")
    else:
        try:
            validate_png(data, size)
        except (ValueError, zlib.error) as error:
            problems.append(f"icon cannot be decoded as a valid PNG: {url} ({error})")

sw = (PREVIEW / "sw.js").read_text(encoding="utf-8")
match = re.search(r"const PRECACHE = \[(.*?)\];", sw, re.S)
precache = set(re.findall(r"'([^']+)'", match.group(1))) if match else set()
for url in ["/", "/index.html", "/app.js", "/db.js", "/icons/app-192.png"]:
    if url not in precache:
        problems.append(f"service worker does not precache {url}")
# Lazy screen modules and the large icon must NOT be precached: they download
# on first real visit via the runtime cache instead of on every install.
for url in ["/js/24-workers.js", "/js/25-accounts.js", "/js/26-expenses.js",
            "/js/35-my-work.js", "/js/36-worker-pay.js", "/icons/app-512.png"]:
    if url in precache:
        problems.append(f"service worker must not precache lazy/optional {url}")

index = (PREVIEW / "index.html").read_text(encoding="utf-8")
for snippet in ('rel="manifest"', 'rel="apple-touch-icon"', 'rel="icon"', "serviceWorker.register('/sw.js')"):
    if snippet not in index:
        problems.append(f"index.html is missing PWA setup: {snippet}")

diagnostics = (PREVIEW / "pwa-diagnostics.html").read_text(encoding="utf-8")
if 'rel="icon"' not in diagnostics or "createImageBitmap" not in diagnostics:
    problems.append("PWA diagnostics must declare and decode a real browser favicon/icon")

build = (ROOT / "tools" / "build-static.js").read_text(encoding="utf-8")
for path in ["manifest.json", "icons/app-192.png", "icons/app-512.png"]:
    if path not in build:
        problems.append(f"static build does not version/include {path}")

headers = (PREVIEW / "_headers").read_text(encoding="utf-8")


def header_block(path):
    match = re.search(rf"^\{path}$\n((?:[ \t]+.*\n)+)", headers, re.M)
    return match.group(1) if match else ""


for path, expected in (("/config.js", "no-store"), ("/sw.js", "no-cache"), ("/index.html", "no-cache")):
    block = header_block(path)
    if expected not in block:
        problems.append(f"_headers: {path} must be served with Cache-Control {expected}")

if problems:
    print("PWA installability contract failed:")
    for problem in problems:
        print(" - " + problem)
    sys.exit(1)

print("PWA installability contract OK — stable manifest identity, same-origin PNG icons, precache and SW registration")
