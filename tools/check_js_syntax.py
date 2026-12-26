"""Guard: the built JavaScript must parse.

The build only minifies and copies, so a file with a duplicate `const` in the
same scope (two FILTER_COLS declarations) still produced a "successful" build
and shipped a white screen. This parses every JS entry the way a browser would
before anything is published.
"""

import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from app_source import app_bundle_text

ROOT = Path(__file__).resolve().parent.parent

# The modules served as their own <script> tag are listed in four places: the
# production server, the static build, the preview server, and the analysis
# helper. They drifted: preview_server.py kept bundling every file, and because
# those modules open a block comment at the top, the preview bundle stopped
# parsing while dist/ — built by the correct list — stayed green and hid it.
def _standalone_sets():
    """(source name, set of module names) for each place that keeps the list."""
    found = {}
    js = (ROOT / "server.js").read_text(encoding="utf-8")
    m = re.search(r"const STANDALONE = new Set\(\[(.*?)\]\)", js, re.S)
    found["server.js"] = set(re.findall(r"'([^']+)'", m.group(1))) if m else set()

    js = (ROOT / "tools" / "build-static.js").read_text(encoding="utf-8")
    m = re.search(r"const STANDALONE = new Set\(\[(.*?)\]\)", js, re.S)
    found["tools/build-static.js"] = set(re.findall(r"'([^']+)'", m.group(1))) if m else set()

    py = (ROOT / "tools" / "preview_server.py").read_text(encoding="utf-8")
    m = re.search(r"STANDALONE = \{(.*?)\}", py, re.S)
    found["tools/preview_server.py"] = set(re.findall(r'"([^"]+)"', m.group(1))) if m else set()

    py = (ROOT / "tools" / "app_source.py").read_text(encoding="utf-8")
    m = re.search(r'if p\.name not in \{(.*?)\}', py, re.S)
    found["tools/app_source.py"] = set(re.findall(r'"([^"]+)"', m.group(1))) if m else set()
    return found


INLINE_SCRIPT = re.compile(r"<script([^>]*)>(.*?)</script>", re.S)


def _inline_scripts():
    """(page name, script number, code) for every inline <script> in preview/*.html.

    These never reach app.js, so parsing the bundle says nothing about them: a
    typo inside one page shipped a diagnostics screen that stayed blank because
    the whole block failed to parse.
    """
    for page in sorted((ROOT / "preview").glob("*.html")):
        html = page.read_text(encoding="utf-8")
        for index, match in enumerate(INLINE_SCRIPT.finditer(html), 1):
            attrs, code = match.group(1), match.group(2)
            if "src=" in attrs or 'type="application/json"' in attrs or not code.strip():
                continue
            yield page.name, index, code


def main():
    node = shutil.which("node")
    if not node:
        print("SYNTAX CHECK: node not found — install Node.js to run this check")
        sys.exit(1)

    drift = _standalone_sets()
    distinct = {frozenset(v) for v in drift.values()}
    if len(distinct) != 1 or not next(iter(distinct)):
        print("SYNTAX CHECK: the standalone module list drifted between servers")
        for name, mods in sorted(drift.items()):
            print(f"  {name}: {', '.join(sorted(mods)) or '(not found)'}")
        sys.exit(1)

    # كل وحدة مستقلة تُفحص منفصلة، وباقي الشاشات تُفحص بعد تجميعها في app.js.
    bundle = app_bundle_text()
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        bundled = Path(tmp) / "app.js"
        bundled.write_text(bundle, encoding="utf-8")
        entries = [
            (bundled, "app.js (bundled)"),
            (ROOT / "preview" / "db.js", "db.js"),
            (ROOT / "preview" / "js" / "12-cut-orders.js", "12-cut-orders.js"),
            (ROOT / "preview" / "js" / "24-workers.js", "24-workers.js"),
            (ROOT / "preview" / "js" / "25-accounts.js", "25-accounts.js"),
            (ROOT / "preview" / "js" / "26-expenses.js", "26-expenses.js"),
            (ROOT / "preview" / "js" / "27-supplies.js", "27-supplies.js"),
            (ROOT / "preview" / "js" / "30-reports.js", "30-reports.js"),
            (ROOT / "preview" / "js" / "34-help.js", "34-help.js"),
            (ROOT / "preview" / "js" / "35-my-work.js", "35-my-work.js"),
            (ROOT / "preview" / "js" / "36-worker-pay.js", "36-worker-pay.js"),
            (ROOT / "preview" / "js" / "40-paging.js", "40-paging.js"),
            (ROOT / "preview" / "js" / "95-realtime.js", "95-realtime.js"),
        ]
        for page, index, code in _inline_scripts():
            inline = Path(tmp) / f"{page}-inline-{index}.js"
            inline.write_text(code, encoding="utf-8")
            entries.append((inline, f"{page} (inline script {index})"))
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

    print("SYNTAX CHECK: bundled app, db.js, and all standalone modules parse")


if __name__ == "__main__":
    main()
