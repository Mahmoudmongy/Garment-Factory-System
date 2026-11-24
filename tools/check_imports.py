#!/usr/bin/env python3
"""Guard: every tool that reads the UI source must actually import its reader.

When app.js was split into preview/js/, ten tools were rewired to call
`app_js_text()` from tools/app_source.py. Two of them were edited by an
insertion anchored on `from pathlib import Path` — a line neither file had —
so the import was silently skipped and the script only failed in CI:

    NameError: name 'app_js_text' is not defined

Neither file is in `npm run check:all`, because both need a database, so the
local suite stayed green. This check reads the source instead of running it,
so it catches the mistake without a database.

    python3 tools/check_imports.py
"""
import ast
import sys
from pathlib import Path

TOOLS = Path(__file__).resolve().parent


def main() -> int:
    problems = []

    for path in sorted(TOOLS.glob("*.py")):
        if path.name in {"app_source.py", "check_imports.py"}:
            continue
        source = path.read_text(encoding="utf-8")
        if "app_js_text" not in source:
            continue
        try:
            tree = ast.parse(source)
        except SyntaxError as e:
            problems.append(f"{path.name}: مش بيتفسّر — {e}")
            continue
        imported = any(
            isinstance(node, ast.ImportFrom)
            and node.module == "app_source"
            and any(a.name == "app_js_text" for a in node.names)
            for node in ast.walk(tree)
        )
        if not imported:
            problems.append(
                f"{path.name}: بيستخدم app_js_text من غير "
                f"`from app_source import app_js_text`"
            )

    if problems:
        print("IMPORT CHECK: FAIL")
        for p in problems:
            print("  - " + p)
        return 1

    print("IMPORT CHECK: كل أداة بتقرا الواجهة بتستورد القارئ بتاعها")
    return 0


if __name__ == "__main__":
    sys.exit(main())
