"""Guard: every filter key passed to view('name', {...}) must be allowed for it.

`view()` silently drops filter keys that are not in its allow list. When
`template_stages` was called with `{template_id}` but only order_id/customer_id/
bundle_id/code/stage_code were allowed, the filter vanished and the screen
rendered the stages of every template at once (duplicate seq numbers, a stray
"بطانه" row inside the shirt template, and a raw `stage1` dependency code).

So the filter allow list is now per view, and this check keeps it honest in
both directions: a key the UI sends but the view does not allow (silently
dropped) and an allowed key the view has no column for (PostgREST error).
"""

import re
import sys
from pathlib import Path

from app_source import app_js_text

ROOT = Path(__file__).resolve().parent.parent
DB = ROOT / "preview" / "db.js"
MIGRATIONS = ROOT / "supabase" / "migrations"

BASE = {"order_id", "customer_id", "bundle_id", "code", "stage_code"}


def read(p):
    return p.read_text(encoding="utf-8")


def filter_cols(src):
    """Per-view extras from FILTER_COLS = {...} in db.js."""
    block = re.search(r"const VIEW_FILTER_COLS = {(.*?)\n  \};", src, re.S)
    if not block:
        print("FILTER GUARD: cannot find FILTER_COLS in preview/db.js")
        sys.exit(1)
    out = {}
    for name, body in re.findall(r"(\w+):\s*\[(.*?)\]", block.group(1), re.S):
        out[name] = BASE | set(re.findall(r"'(\w+)'", body)) - {"BASE_FILTER_COLS"}
    return out


def called_keys(src):
    """view('name', { key: ... }) → {name: {keys}}."""
    out = {}
    for name, body in re.findall(r"view\('(\w+)',\s*\{([^}]*)\}", src):
        keys = set(re.findall(r"(\w+)\s*:", body))
        if keys:
            out.setdefault(name, set()).update(keys)
    return out


def view_columns():
    """Columns each v_ui_* view exposes, from the latest migration definition.

    Handle CTE-backed views by reading the SELECT/FROM at parenthesis depth 0;
    inner CTE SELECTs are not the view's public column list.
    """
    def clean_sql(text):
        text = re.sub(r'/\\*.*?\\*/', ' ', text, flags=re.S)
        return re.sub(r'--[^\\n]*', ' ', text)

    def top_level_select_list(text):
        depth = 0
        quote = None
        start = None
        i = 0
        while i < len(text):
            ch = text[i]
            if quote:
                if ch == quote:
                    if quote == "'" and i + 1 < len(text) and text[i + 1] == "'":
                        i += 2
                        continue
                    quote = None
                i += 1
                continue
            if ch in ("'", '"'):
                quote = ch
                i += 1
                continue
            if ch == '(':
                depth += 1
                i += 1
                continue
            if ch == ')':
                depth = max(0, depth - 1)
                i += 1
                continue
            if depth == 0:
                m = re.match(r'(?i)select\\b', text[i:])
                if m:
                    start = i + m.end()
                    i = start
                    continue
                m = re.match(r'(?i)from\\b', text[i:])
                if m and start is not None:
                    return text[start:i]
            i += 1
        return None

    def split_top_level(text):
        items = []
        depth = 0
        quote = None
        start = 0
        i = 0
        while i < len(text):
            ch = text[i]
            if quote:
                if ch == quote:
                    if quote == "'" and i + 1 < len(text) and text[i + 1] == "'":
                        i += 2
                        continue
                    quote = None
                i += 1
                continue
            if ch in ("'", '"'):
                quote = ch
            elif ch == '(':
                depth += 1
            elif ch == ')':
                depth = max(0, depth - 1)
            elif ch == ',' and depth == 0:
                items.append(text[start:i].strip())
                start = i + 1
            i += 1
        tail = text[start:].strip()
        if tail:
            items.append(tail)
        return items

    cols = {}
    for path in sorted(MIGRATIONS.glob("*.sql")):
        sql = read(path)
        for name, body in re.findall(
            r'create or replace view public\\.(\\w+) as(.*?);\\n', sql, re.S | re.I
        ):
            select_list = top_level_select_list(clean_sql(body))
            if select_list is None:
                continue
            cols[name] = set()
            for item in split_top_level(select_list):
                alias = re.search(r'\\bas\\s+"?([a-z_]\\w*)"?\\s*$', item, re.I)
                if alias:
                    cols[name].add(alias.group(1).lower())
                    continue
                identifiers = re.findall(r'\\b([a-z_]\\w*)\\b', item, re.I)
                if identifiers:
                    cols[name].add(identifiers[-1].lower())
    return cols

def main():
    db = read(DB)
    app = app_js_text()

    views = dict(re.findall(r"^\s+(\w+):\s+'(\w+)',", db, re.M))
    extras = filter_cols(db)
    columns = view_columns()

    problems = []
    for name, keys in sorted(called_keys(app).items()):
        allowed = BASE | extras.get(name, set())
        dropped = sorted(keys - allowed)
        if dropped:
            problems.append(
                f"view('{name}') sends {dropped} but they are not allowed — "
                "db.js drops them silently, so the screen shows unfiltered rows"
            )
        table = views.get(name)
        if table and table.startswith("v_"):
            have = columns.get(table)
            if have:
                for key in sorted(keys & allowed):
                    if key not in have:
                        problems.append(
                            f"view('{name}') filters on '{key}' but {table} has no "
                            "such column — PostgREST will reject the request"
                        )

    if problems:
        print("FILTER GUARD: problems found")
        for p in problems:
            print("  - " + p)
        sys.exit(1)

    total = sum(len(v) for v in called_keys(app).values())
    print(f"FILTER GUARD: {len(called_keys(app))} filtered views, all {total} keys allowed")


if __name__ == "__main__":
    main()
