#!/usr/bin/env python3
"""Run the SQL suites in supabase/tests against a live Postgres.

Usage:
    python3 tools/run_sql_tests.py --dsn postgresql://postgres:postgres@127.0.0.1:5432/gf3 --rebuild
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
SUPABASE_SHIM = ROOT / "tools/local_supabase_shim.sql"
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
        # In dsn mode the database name is part of the URL; deriving it here keeps
        # --rebuild from dropping a database the caller never named.
        if container:
            self.db = db
        else:
            self.db = dsn.rsplit("/", 1)[-1].split("?")[0]

    def run(self, sql_text):
        if self.container:
            cmd = ["docker", "exec", "-i", self.container,
                   "psql", "-U", "postgres", "-d", self.db,
                   "-v", "ON_ERROR_STOP=0", "-q", "-tA"]
        else:
            cmd = ["psql", self.dsn, "-v", "ON_ERROR_STOP=0", "-q", "-tA"]
        return subprocess.run(cmd, input=sql_text, capture_output=True, text=True)

    def run_admin(self, sql_text):
        """Run SQL against the maintenance database, to create or drop databases."""
        if self.container:
            cmd = ["docker", "exec", "-i", self.container,
                   "psql", "-U", "postgres", "-d", "postgres",
                   "-v", "ON_ERROR_STOP=1", "-q", "-tA"]
        else:
            admin = self.dsn.rsplit("/", 1)[0] + "/postgres"
            cmd = ["psql", admin, "-v", "ON_ERROR_STOP=1", "-q", "-tA"]
        return subprocess.run(cmd, input=sql_text, capture_output=True, text=True)


def rebuild(psql, db):
    """Drop the database and build it from the migrations, so a run starts clean.

    The suites assert invariants of a freshly migrated database (one default
    workflow template, a seeded chart of accounts). Another test that mutates the
    same database would otherwise make those assertions fail for reasons that
    have nothing to do with the code under test.
    """
    r = psql.run_admin(
        f"drop database if exists {db} with (force); create database {db};")
    if r.returncode != 0:
        print(f"FAILED to recreate {db}")
        print(r.stderr.strip()[:2000])
        sys.exit(1)

    migs = sorted((ROOT / "supabase/migrations").glob("*.sql"))
    for path in [SUPABASE_SHIM] + migs:
        r = psql.run(path.read_text())
        if r.returncode != 0 or "ERROR" in r.stderr:
            print(f"FAILED to apply {path.name}")
            print(r.stderr.strip()[:2000])
            sys.exit(1)
    print(f"rebuilt {db} from {len(migs)} migrations")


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
        stderr_lines = r.stderr.strip().splitlines()
        error_indexes = [i for i, line in enumerate(stderr_lines) if "ERROR:" in line]
        failed_assertions = [line for line in r.stdout.splitlines() if line.strip().startswith("not ok")]
        tap_details = [line for line in r.stdout.splitlines()
                       if line.strip()[:1].isdigit() and "|" in line]
        for line in failed_assertions + tap_details:
            print(f"      {line.strip()}")
        if error_indexes:
            for index in error_indexes[:3]:
                start = max(0, index - 3)
                end = min(len(stderr_lines), index + 5)
                for line in stderr_lines[start:end]:
                    print(f"      {line}")
                if index != error_indexes[min(2, len(error_indexes) - 1)]:
                    print("      ...")
        else:
            error_lines = (r.stdout + r.stderr).strip().splitlines()
            sample = error_lines[:12] + (["      ..."] if len(error_lines) > 24 else []) + error_lines[-12:]
            for line in sample:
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
    ap.add_argument("--rebuild", action="store_true",
                    help="drop and recreate the database from the migrations first")
    args = ap.parse_args()

    psql = Psql(dsn=args.dsn, container=args.container, db=args.db)

    if args.rebuild:
        rebuild(psql, psql.db)

    if not args.skip_seed:
        apply_file(psql, SHIM)
        apply_file(psql, SEED)

        # Product migrations revoke PUBLIC EXECUTE. Re-open only the pgTAP
        # assertion helpers in this disposable database; never in product SQL.
        tap_grants = """
        grant execute on function public.no_plan(), public.plan(integer),
          public.ok(boolean,text), public.is(anycompatible,anycompatible,text),
          public.isnt(anycompatible,anycompatible,text), public.matches(text,text,text),
          public.cmp_ok(anycompatible,text,anycompatible,text),
          public.throws_ok(text,text), public.throws_ok(text,text,text), public.throws_ok(text,text,text,text), public.lives_ok(text,text),
          public.finish() to authenticated;
        grant select, insert on tap.results to authenticated;
        grant usage, select on all sequences in schema tap to authenticated;
        """
        r = psql.run(tap_grants)
        if r.returncode != 0 or "ERROR" in r.stderr:
            print("FAILED to grant isolated TAP helpers")
            print(r.stderr.strip()[:2000])
            return 1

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
