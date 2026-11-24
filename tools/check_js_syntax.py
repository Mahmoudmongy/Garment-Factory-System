"""Guard: the built JavaScript must parse.

The build only minifies and copies, so a file with a duplicate `const` in the
same scope (two FILTER_COLS declarations) still produced a "successful" build
and shipped a white screen. This parses every JS entry the way a browser would
before anything is published.
"""

import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGETS = [ROOT / "preview" / "app.js", ROOT / "preview" / "db.js"]


def main():
    node = shutil.which("node")
    if not node:
        print("SYNTAX CHECK: node not found — install Node.js to run this check")
        sys.exit(1)

    failures = []
    for path in TARGETS:
        res = subprocess.run(
            [node, "--check", str(path)], capture_output=True, text=True
        )
        if res.returncode != 0:
            failures.append((path.relative_to(ROOT), res.stderr.strip()))

    if failures:
        print("SYNTAX CHECK: JavaScript does not parse")
        for name, err in failures:
            print(f"  {name}:")
            for line in err.splitlines()[:6]:
                print("    " + line)
        sys.exit(1)

    print(f"SYNTAX CHECK: {len(TARGETS)} JavaScript files parse")


if __name__ == "__main__":
    main()
