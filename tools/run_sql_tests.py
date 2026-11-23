#!/usr/bin/env python3
"""Run the SQL suites in supabase/tests against a live Postgres.

Usage:
    python3 tools/run_sql_tests.py --dsn postgresql://postgres:postgres@127.0.0.1:5432/gf3
    python3 tools/run_sql_tests.py            # uses $PREVIEW_DSN, then the local default

Exit code is 0 only when every suite passes.

Two checks beyond "did psql exit 0", because both have bitten this repo:

  * The declared plan must equal the assertions that actually ran. A suite that
    says plan(21) but runs 22 is a bug in the suite, and the shim only reports it
    as a count mismatch buried in the output.
  * A suite that errors out mid-file leaves the rest unrun, so psql can exit 0
    having tested almost nothing. Any ERROR on stderr fails the run.
"""
import argparse
import os
import re
import subprocess
import sys
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
TESTS = ROOT / "supabase/tests"
SHIM = ROOT / "tools/pgtap_shim.sql"
SEED = ROOT / "tools/seed_base.sql"


class Psql:
    """psql either over a local socket or inside a container.

    CI has no psql on the runner image, only a Postgres container, so the same
    suites have to run through `docker exec`. Content is piped on stdin rather
    than passed with -f, because the file paths do not exist inside the
    container.
    """

    def __init__(self, dsn=None, container=None, db="postgres"):
        self.dsn = dsn
        self.container = container
        self.db = db

    def run(self, sql_text):
        if self.container:
            cmd = ["docker", "exec", "-i", self.container,
                   "psql", "-U", "postgres", "-d", self.db,
                   "-v", "ON_ERROR_STOP=0", "-q", "-tA"]
        else:
            cmd = ["psql", self.dsn, "-v", "ON_ERROR_STOP=0", "-q", "-tA"]
        return subprocess.run(cmd, input=sql_text, capture_output=True, text=True)


def apply_file(psql, path):
    r = psql.run(path.read_text())
    if r.returncode != 0 or "ERROR" in r.stderr:
        print(f"FAILED to apply {path}")
        print(r.stderr.strip()[:2000])
        sys.exit(1)


def check_suite(path, psql):
    text = path.read_text()
    declared = re.search(r"select\s+plan\((\d+)\)", text)
    declared = int(declared.group(1)) if declared else None

    r = psql.run(text)
    out = r.stdout + r.stderr

    if "ERROR" in r.stderr:
        print(f"FAIL {path.name}: the suite errored before finishing")
        for line in r.stderr.strip().splitlines()[:8]:
            print(f"      {line}")
        return False

    m = re.search(r"# (\d+) of (\d+) assertions failed", out)
    if not m:
        print(f"FAIL {path.name}: no TAP summary — did finish() run?")
        return False

    failed, total = int(m.group(1)), int(m.group(2))
    if declared is not None and declared != total:
        print(f"FAIL {path.name}: plan({declared}) but {total} assertions ran")
        return False
    if failed:
        print(f"FAIL {path.name}: {failed} of {total} assertions failed")
        for line in out.splitlines():
            if line.startswith("not ok"):
                print(f"      {line}")
        return False

    print(f"ok   {path.name}: {total} assertions")
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dsn", default=os.environ.get("PREVIEW_DSN")
                    or "postgresql://postgres:postgres@127.0.0.1:5432/gf3")
    ap.add_argument("--container", default=os.environ.get("GF_CONTAINER"),
                    help="run psql inside this Docker container instead of using --dsn")
    ap.add_argument("--db", default=os.environ.get("GF_DB", "postgres"))
    ap.add_argument("--skip-seed", action="store_true",
                    help="assume the database is already migrated and seeded")
    args = ap.parse_args()

    psql = Psql(dsn=args.dsn, container=args.container, db=args.db)

    if not args.skip_seed:
        apply_file(psql, SHIM)
        apply_file(psql, SEED)

    suites = sorted(TESTS.glob("*.test.sql"))
    if not suites:
        print(f"no suites found in {TESTS}")
        return 1

    results = [check_suite(p, psql) for p in suites]
    passed = sum(results)
    print(f"\n{passed}/{len(results)} suites passed")
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
