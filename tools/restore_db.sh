#!/usr/bin/env bash
# Restores a dump made by tools/backup_db.sh and proves it landed: the restored database must
# produce the same manifest (object counts, row counts, money and stock totals) as the source
# had when the dump was taken. A clean pg_restore exit is not evidence on its own.
#
# Usage:
#   tools/restore_db.sh --file backups/gfs-….dump --dsn "$TARGET_DSN"
#   tools/restore_db.sh --file backups/gfs-….dump --container gfspg --db restore_check
#
# Options: --force (recreate the target; it is dropped) · --no-verify · --keep-dump
#          --schema NAME (repeatable: restore only these schemas, e.g. public)
#          --tolerate-errors (pg_restore keeps going after an object fails; the manifest still
#                             has to match, so a missing table is still caught)
set -euo pipefail
cd "$(dirname "$0")/.."

FILE=""
CONTAINER=""
DSN=""
DB=""
FORCE=0
VERIFY=1
TOLERATE=0
SCHEMAS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --file) FILE="${2:?--file needs a value}"; shift 2 ;;
    --container) CONTAINER="${2:?--container needs a value}"; shift 2 ;;
    --dsn) DSN="${2:?--dsn needs a value}"; shift 2 ;;
    --db) DB="${2:?--db needs a value}"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --schema) SCHEMAS+=("${2:?--schema needs a value}"); shift 2 ;;
    --tolerate-errors) TOLERATE=1; shift ;;
    --no-verify) VERIFY=0; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

[ -n "$FILE" ] || { printf 'pass --file <dump>\n' >&2; exit 2; }
[ -s "$FILE" ] || { printf 'no such dump: %s\n' "$FILE" >&2; exit 2; }
if [ -z "$CONTAINER" ] && [ -z "$DSN" ]; then printf 'pass --container NAME or --dsn URL\n' >&2; exit 2; fi
if [ -n "$CONTAINER" ] && [ -n "$DSN" ]; then printf 'pass --container or --dsn, not both\n' >&2; exit 2; fi
if [ -n "$CONTAINER" ] && [ -z "$DB" ]; then printf '--container needs --db <target database>\n' >&2; exit 2; fi

SCHEMA_ARGS=()
for s in ${SCHEMAS[@]+"${SCHEMAS[@]}"}; do SCHEMA_ARGS+=("--schema=$s"); done
RESTORE_STRICT=(--exit-on-error)
[ "$TOLERATE" = 1 ] && RESTORE_STRICT=()

if [ -n "$CONTAINER" ]; then
  sql() { docker exec -i "$CONTAINER" psql -U postgres -d "${DB:-postgres}" -q -A -t "$@" </dev/null; }
  admin_sql() { docker exec -i "$CONTAINER" psql -U postgres -d postgres -q -A -t "$@" </dev/null; }
else
  command -v pg_restore >/dev/null || { printf 'pg_restore not found on PATH\n' >&2; exit 2; }
  sql() { psql "$DSN" -q -A -t "$@" </dev/null; }
fi

# ── prepare the target ────────────────────────────────────────────────────────
if [ -n "$CONTAINER" ]; then
  exists=$(admin_sql -c "select 1 from pg_database where datname = '$DB'")
  if [ "$FORCE" = 1 ] && [ -n "$exists" ]; then
    printf '== dropping and recreating database %s ==\n' "$DB"
    admin_sql -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = '$DB'" >/dev/null
    admin_sql -c "drop database \"$DB\"" >/dev/null
    exists=""
  fi
  if [ -n "$exists" ]; then
    tables=$(sql -c "select count(*) from pg_tables where schemaname = 'public'" 2>/dev/null || printf 'ERR')
    [ "$tables" != "ERR" ] || { printf 'cannot reach database %s\n' "$DB" >&2; exit 1; }
    if [ "$tables" != "0" ]; then
      printf 'target %s already holds %s public tables; use a new database or pass --force\n' "$DB" "$tables" >&2
      exit 3
    fi
  fi
  if [ -z "$exists" ]; then
    printf '== creating database %s ==\n' "$DB"
    admin_sql -c "create database \"$DB\"" >/dev/null
  fi
else
  tables=$(sql -c "select count(*) from pg_tables where schemaname = 'public'" 2>/dev/null || printf 'ERR')
  [ "$tables" != "ERR" ] || { printf 'cannot reach the target database\n' >&2; exit 1; }
  if [ "$tables" != "0" ]; then
    if [ "$FORCE" != 1 ]; then
      printf 'target already holds %s public tables; restore into an empty database or pass --force\n' "$tables" >&2
      exit 3
    fi
    printf '== clearing public and auth schemas of the target (--force) ==\n'
    sql -c "drop schema if exists public cascade; create schema public;
            drop schema if exists auth cascade;" >/dev/null
  fi
fi

# ── restore ──────────────────────────────────────────────────────────────────
started=$(date +%s)
printf '== restoring %s (%s) ==\n' "$FILE" "$(du -h "$FILE" | cut -f1)"
rc=0
if [ -n "$CONTAINER" ]; then
  docker exec -i "$CONTAINER" pg_restore -U postgres -d "$DB" --no-owner --no-privileges \
    ${SCHEMA_ARGS[@]+"${SCHEMA_ARGS[@]}"} ${RESTORE_STRICT[@]+"${RESTORE_STRICT[@]}"} < "$FILE" || rc=$?
  docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -q -f - < tools/db_manifest.sql > "$FILE.restored.txt"
else
  pg_restore --dbname="$DSN" --no-owner --no-privileges \
    ${SCHEMA_ARGS[@]+"${SCHEMA_ARGS[@]}"} ${RESTORE_STRICT[@]+"${RESTORE_STRICT[@]}"} "$FILE" || rc=$?
  psql "$DSN" -q -f - < tools/db_manifest.sql > "$FILE.restored.txt"
fi
# pg_restore exits 1 when it finished but skipped objects it could not apply. That is only
# acceptable with --tolerate-errors, and only because the manifest below still has to match.
if [ "$rc" != 0 ] && { [ "$TOLERATE" != 1 ] || [ "$rc" -gt 1 ]; }; then
  printf 'pg_restore failed (exit %s)\n' "$rc" >&2
  exit "$rc"
fi
printf '== restored in %ss ==\n' "$(( $(date +%s) - started ))"

if [ "$VERIFY" = 0 ]; then
  printf 'verification skipped (--no-verify); manifest written to %s.restored.txt\n' "$FILE"
  exit 0
fi

# ── prove it ─────────────────────────────────────────────────────────────────
expected="$FILE.manifest.txt"
if [ ! -s "$expected" ]; then
  printf 'no manifest next to the dump (%s); cannot verify. Re-run the backup or pass --no-verify.\n' "$expected" >&2
  exit 1
fi

if diff -u "$expected" "$FILE.restored.txt" > "$FILE.diff.txt"; then
  printf 'RESTORE VERIFIED — %s identical lines\n' "$(wc -l < "$expected" | tr -d ' ')"
  grep '^money|' "$FILE.restored.txt" | sed 's/^money|/   /' | head -20
  rm -f "$FILE.diff.txt"
else
  printf 'RESTORE MISMATCH — the restored database does not match the dump:\n' >&2
  head -25 "$FILE.diff.txt" >&2
  printf 'full diff: %s.diff.txt\n' "$FILE" >&2
  exit 1
fi
