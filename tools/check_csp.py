#!/usr/bin/env python3
"""يحمي سياسة أمان المحتوى قبل ما توصل للمستخدم.

CSP الغلط مش بيبان في الفحص العادي: الشاشة بتفتح بيضاء أو زرار مش بيرد،
والسبب رسالة في الـ console محدش بيقراها في مصنع. الفحص ده بيتأكد من تلات حاجات:

1. مفيش on<event>="..." مضمّن في أي مستند أو قالب — دي الحاجة الوحيدة اللي
   script-src بيقفلها ومش بتتعالج ببصمة.
2. الـ CSP اللي في dist/_headers فيها بصمة كل سكربت مضمّن فعلًا (والبصمات
   بتتحسب هنا بلغة تانية غير اللي بناها، فلو الاتنين متفقين يبقى صح).
3. script-src مفيهاش 'unsafe-inline'، والسيرفر (server.js) بيبعت نفس السياسة.
"""
import base64
import hashlib
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PREVIEW = ROOT / 'preview'
DIST = ROOT / 'dist'

fails = []

HANDLER = re.compile(r'\son[a-z]+\s*=\s*"', re.I)
INLINE_SCRIPT = re.compile(r'<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>', re.S | re.I)


def hashes_of(html: str):
    return ["'sha256-" + base64.b64encode(hashlib.sha256(m.group(1).encode()).digest()).decode() + "'"
            for m in INLINE_SCRIPT.finditer(html)]


# 1) المعالجات المضمّنة
sources = sorted(list(PREVIEW.glob('*.html')) + list(PREVIEW.glob('*.js')) + list((PREVIEW / 'js').glob('*.js')))
for path in sources:
    for lineno, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
        if HANDLER.search(line):
            fails.append(f'{path.relative_to(ROOT)}:{lineno}: معالج مضمّن on...="..." — CSP هيمنعه')

# 2) البصمات داخل dist/_headers
headers = DIST / '_headers'
index = DIST / 'index.html'
if not headers.exists() or not index.exists():
    fails.append('dist/ مش مبني — شغّل node tools/build-static.js الأول')
else:
    csp_line = next((l for l in headers.read_text(encoding='utf-8').splitlines()
                     if l.strip().startswith('Content-Security-Policy:')), '')
    if not csp_line:
        fails.append('dist/_headers: مفيش Content-Security-Policy')
    else:
        policy = csp_line.split(':', 1)[1].strip()
        directives = dict(
            (part.split(' ', 1)[0], part.split(' ', 1)[1].split())
            for part in (p.strip() for p in policy.split(';')) if part
        )
        script_src = directives.get('script-src', [])
        if "'unsafe-inline'" in script_src:
            fails.append("script-src فيها 'unsafe-inline' — السياسة بقت بلا معنى")
        expected = set()
        for doc in DIST.glob('*.html'):
            expected |= set(hashes_of(doc.read_text(encoding='utf-8')))
        missing = expected - set(script_src)
        if missing:
            fails.append('بصمات ناقصة في script-src: ' + ', '.join(sorted(missing)))
        stale = set(h for h in script_src if h.startswith("'sha256-")) - expected
        if stale:
            fails.append('بصمات قديمة في script-src مش بتطابق أي سكربت: ' + ', '.join(sorted(stale)))
        for must in ("'self'",):
            if must not in directives.get('default-src', []):
                fails.append(f'default-src لازم تحتوي {must}')
        for block in ('object-src', 'base-uri', 'frame-ancestors'):
            if block not in directives:
                fails.append(f'{block} ناقصة من السياسة')
        if not any(l.strip().startswith('Strict-Transport-Security:') for l in
                   headers.read_text(encoding='utf-8').splitlines()):
            fails.append('dist/_headers: مفيش Strict-Transport-Security')

# 3) السيرفر بيبعت نفس السياسة
server = (ROOT / 'server.js').read_text(encoding='utf-8')
if "require('./tools/csp')" not in server:
    fails.append("server.js: مش بيستخدم tools/csp.js — السياسة هتختلف بين Railway وCloudflare")
if server.count("'Content-Security-Policy': CSP") < 2:
    fails.append('server.js: مش بيبعت CSP في كل الردود')

if fails:
    print('CSP CHECK: FAIL')
    for item in fails:
        print('  - ' + item)
    sys.exit(1)

print('CSP CHECK: OK — مفيش معالجات مضمّنة، والبصمات مطابقة، والسياسة واحدة في الاتنين')
