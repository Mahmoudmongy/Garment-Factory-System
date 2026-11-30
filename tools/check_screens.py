"""يفحص اكتمال الشكل في كل الشاشات من غير متصفح.

بيدور على 4 أنواع نقص:
1. صفحة في ROUTES بتستدعي دالة مش معرّفة.
2. صفحة بترجّع HTML فيه عنصر مفتوح ومقفولش (div/card/table).
3. صفحة من غير عنوان (pageHead) — تطلع فاضية من غير سياق.
4. زر/رابط بـ id أو data-attribute ومفيش له معالج في نفس الصفحة.

الخروج بكود 1 لو فيه مشاكل.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path
from app_source import app_js_text



def main() -> int:
    js = app_js_text()
    problems: list[str] = []

    # Static font contract: the app uses Times New Roman and interactive
    # controls inherit it. Runtime rendering still requires a real browser.
    index_path = Path(__file__).resolve().parents[1] / "preview" / "index.html"
    html = index_path.read_text(encoding="utf-8")
    if 'font-family:"Times New Roman",Times,serif;' not in html or "Noto+Naskh+Arabic" in html:
        problems.append("الخط الأساسي Times New Roman غير مربوط أو ما زال خط خارجي موجودًا")
    if '.mono{font-family:"Times New Roman",Times,serif;' not in html:
        problems.append("أكواد المستندات لا تستخدم Times New Roman")
    if "button,input,select,textarea{font-family:inherit}" not in html:
        problems.append("الأزرار والحقول لا ترث خط الواجهة الأساسي")
    db_source = (Path(__file__).resolve().parents[1] / "preview" / "db.js").read_text(encoding="utf-8")
    if "oPhotoRemove" not in js or "OB.removeOrderModelImage" not in js or "removeOrderModelImage" not in db_source:
        problems.append("مسار إزالة صورة الموديل واستبدالها غير مكتمل في الواجهة وطبقة البيانات")


    routes = re.search(r'const ROUTES = \{(.*?)\};', js, re.S)
    if not routes:
        print('COMPLETENESS CHECK: مفيش ROUTES')
        return 1

    page_fns = set(re.findall(r'page[A-Z]\w*', routes.group(1)))
    defined = set(re.findall(r'^(?:async )?function (\w+)', js, re.M))
    for fn in sorted(page_fns - defined):
        problems.append(f'صفحة في ROUTES ودالتها مش معرّفة: {fn}')

    # كل صفحة لازم تبدأ بعنوان
    for fn in sorted(page_fns & defined):
        body = function_body(js, fn)
        if not body:
            continue
        if 'pageHead(' not in body and 'loading()' not in body:
            problems.append(f'{fn}: مفيش pageHead — الشاشة هتطلع من غير عنوان')
        problems.extend(check_balanced(fn, body))
        problems.extend(check_handlers(fn, body, js))

    if problems:
        print(f'COMPLETENESS CHECK: {len(problems)} مشكلة')
        for p in problems:
            print('  -', p)
        return 1

    print(f'COMPLETENESS CHECK: {len(page_fns)} شاشة، كلها مكتملة')
    return 0


def function_body(js: str, name: str) -> str:
    m = re.search(rf'^(?:async )?function {name}\s*\(', js, re.M)
    if not m:
        return ''
    i = js.find('{', m.end())
    if i < 0:
        return ''
    depth, j = 0, i
    while j < len(js):
        if js[j] == '{':
            depth += 1
        elif js[j] == '}':
            depth -= 1
            if depth == 0:
                return js[i:j + 1]
        j += 1
    return ''


def check_balanced(name: str, body: str) -> list[str]:
    """يتأكد أن وسوم HTML المفتوحة في template literals مقفولة."""
    out = []
    for tag in ('div', 'table', 'section'):
        opened = len(re.findall(rf'<{tag}\b', body))
        closed = len(re.findall(rf'</{tag}>', body))
        # <div ... /> نادرة في هذا الكود، فالمقارنة المباشرة كافية
        if opened != closed:
            out.append(f'{name}: <{tag}> مفتوح {opened} ومقفول {closed}')
    return out


def check_handlers(name: str, body: str, js: str) -> list[str]:
    """كل id بيتولد في الصفحة لازم يكون له معالج في أي مكان في الملف.
    الحاويات اللي بتتملي من دوال تانية مش ناقصة، فالبحث في الملف كله."""
    out = []
    # الحاويات بتتملي من دوال تانية، فبنفحص العناصر التفاعلية بس.
    ids = set(re.findall(
        r'<(button|input|select|textarea|a)\b[^>]*id="([A-Za-z][\w-]*)"', body))
    for _, el in sorted(ids):
        if (re.search(rf"\$\('#{re.escape(el)}'\)", js)
                # المحدّد ممكن يتبعت لدالة مساعدة: onDateFilter('#aFrom', ...)
                or re.search(rf"['\"]#{re.escape(el)}['\"]", js)
                or f"'{el}'" in js
                or re.search(rf"querySelector(?:All)?\([^)]*\b{re.escape(el)}\b", js)):
            continue
        out.append(f'{name}: العنصر #{el} مفيش له معالج')
    return out


if __name__ == '__main__':
    sys.exit(main())
