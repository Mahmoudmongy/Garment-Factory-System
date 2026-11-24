"""يفحص تناسق ألوان الواجهة: كل لون لازم يطلع من توكن في :root،
واللي مكتوب صريح لازم يكون له سبب موثّق.

الفحص بيمسك 4 أنواع مشاكل:
1. متغير مستخدم في app.js ومعرّفش في index.html (بيرجع لقيمة احتياطية أو لا شيء).
2. لون hex مكتوب صريح في app.js وهو أصلاً موجود كتوكن.
3. لون hex مش من اللوحة ومش في قائمة المسموح (نافذة الطباعة والباركود).
4. توكن معرّف ومش مستخدم (تكرار أو بقايا).

الخروج بكود 1 لو فيه مشاكل، عشان يشتغل في CI.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path
from app_source import app_js_text

ROOT = Path(__file__).resolve().parent.parent
CSS = ROOT / 'preview' / 'index.html'

# نافذة الطباعة مستند مستقل مالوش وصول لتوكنز التطبيق، والباركود بيرسم
# SVG بألوان لازم تكون صريحة. الاتنين برّه نظام التوكنز بقصد.
ALLOWED_CONTEXTS = ('printDoc', 'barcodeSVG', 'qrSVG')
ALLOWED_COLOURS = {'#fff', '#000', '#faf8f4'}


def read(path: Path) -> str:
    return path.read_text(encoding='utf-8')


def defined_tokens(css: str) -> set[str]:
    block = re.search(r':root\s*\{(.*?)\}', css, re.S)
    if not block:
        return set()
    return set(re.findall(r'(--[a-z0-9-]+)\s*:', block.group(1)))


def js_function_bodies(js: str) -> dict[str, str]:
    """يرجّع جسم كل دالة top-level عشان نعرف سياق كل لون."""
    bodies: dict[str, str] = {}
    for m in re.finditer(r'^function\s+([A-Za-z_$][\w$]*)\s*\(', js, re.M):
        name = m.group(1)
        start = m.end()
        depth = 0
        i = js.find('{', start)
        if i < 0:
            continue
        j = i
        while j < len(js):
            if js[j] == '{':
                depth += 1
            elif js[j] == '}':
                depth -= 1
                if depth == 0:
                    break
            j += 1
        bodies[name] = js[i:j + 1]
    return bodies


def main() -> int:
    css, js = read(CSS), app_js_text()
    tokens = defined_tokens(css)
    problems: list[str] = []

    used = set(re.findall(r'var\((--[a-z0-9-]+)', js + css))
    for v in sorted(used - tokens):
        problems.append(f'متغير مستخدم وغير معرّف: {v}')

    # الألوان الصريحة المسموح بها داخل دوال معينة فقط.
    bodies = js_function_bodies(js)
    allowed_lines = {i for name in ALLOWED_CONTEXTS if name in bodies
                     for i in range(js.count('\n', 0, js.find(bodies[name])),
                                    js.count('\n', 0, js.find(bodies[name]) + len(bodies[name])) + 1)}

    token_values = {v.lower() for v in re.findall(r'--[a-z0-9-]+\s*:\s*(#[0-9a-fA-F]{3,8})', css)}
    for lineno, line in enumerate(js.splitlines(), 1):
        for colour in re.findall(r'#[0-9a-fA-F]{3,8}\b', line):
            low = colour.lower()
            if lineno in allowed_lines or low in ALLOWED_COLOURS:
                continue
            if low in token_values:
                problems.append(f'سطر {lineno}: لون من اللوحة مكتوب صريح ({colour}) — استخدم التوكن')
            else:
                problems.append(f'سطر {lineno}: لون خارج اللوحة ({colour})')

    unused = sorted(tokens - used)
    for v in unused:
        problems.append(f'توكن معرّف وغير مستخدم: {v}')

    if problems:
        print(f'COLOUR CHECK: {len(problems)} مشكلة')
        for p in problems:
            print('  -', p)
        return 1

    print(f'COLOUR CHECK: {len(tokens)} توكن، كل الألوان من اللوحة')
    return 0


if __name__ == '__main__':
    sys.exit(main())
