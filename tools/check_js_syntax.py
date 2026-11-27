"""Guard: the built JavaScript must parse.

The build only minifies and copies, so a file with a duplicate `const` in the
same scope (two FILTER_COLS declarations) still produced a "successful" build
and shipped a white screen. This parses every JS entry the way a browser would
before anything is published.
"""

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from app_source import app_bundle_text

ROOT = Path(__file__).resolve().parent.parent


def main():
    node = shutil.which("node")
    if not node:
        print("SYNTAX CHECK: node not found — install Node.js to run this check")
        sys.exit(1)

    # الواجهة الأساسية بتتلزق في app.js؛ التقارير والترقيم وحدتان منفصلتان.
    # نفحص الناتج الفعلي وكل وحدة مستقلة أيضًا.
    bundle = app_bundle_text()
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        bundled = Path(tmp) / "app.js"
        bundled.write_text(bundle, encoding="utf-8")
        entries = [
            (bundled, "app.js (bundled)"),
            (ROOT / "preview" / "db.js", "db.js"),
            (ROOT / "preview" / "js" / "12-cut-orders.js", "12-cut-orders.js"),
            (ROOT / "preview" / "js" / "30-reports.js", "30-reports.js"),
            (ROOT / "preview" / "js" / "34-help.js", "34-help.js"),
            (ROOT / "preview" / "js" / "40-paging.js", "40-paging.js"),
            (ROOT / "preview" / "js" / "95-realtime.js", "95-realtime.js"),
        ]
        for path, name in entries:
            res = subprocess.run(
                [node, "--check", str(path)], capture_output=True, text=True
            )
            if res.returncode != 0:
                failures.append((name, res.stderr.strip()))

    if failures:
        print("SYNTAX CHECK: JavaScript does not parse")
        for name, err in failures:
            print(f"  {name}:")
            for line in err.splitlines()[:6]:
                print("    " + line)
        sys.exit(1)

    print("SYNTAX CHECK: bundled app, db.js, reports, paging, router, and realtime parse")


if __name__ == "__main__":
    main()
