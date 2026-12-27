#!/usr/bin/env bash
# Backs up one database: a custom-format dump, a manifest of what it contained, and a
# checksum, all in a 0700 directory of 0600 files. The manifest is what makes a restore
# verifiable — see tools/restore_db.sh.
#
# Usage:
#   tools/backup_db.sh --dsn "$DATABASE_URL" [--out backups]
#   tools/backup_db.sh --container gfspg [--db postgres] [--out backups]
#   BACKUP_DSN=... tools/backup_db.sh
#
# Options: --keep N (default 14) · --schema NAME (repeatable) · --force (skip the identity check)
set -euo pipefail
cd "$(dirname "$0")/.."

CONTAINER=""
DSN=""
DB="postgres"
OUT="backups"
KEEP=14
SCHEMAS=()
FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --dsn) DSN="${2:?--dsn needs a value}"; shift 2 ;;
    --container) CONTAINER="${2:?--container needs a value}"; shift 2 ;;
    --db) DB="${2:?--db needs a value}"; shift 2 ;;
    --out) OUT="${2:?--out needs a value}"; shift 2 ;;
    --keep) KEEP="${2:?--keep needs a value}"; shift 2 ;;
    --schema) SCHEMAS+=("${2:?--schema needs a value}"); shift 2 ;;
    --force) FORCE=1; shift ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ -z "$CONTAINER" ] && [ -z "$DSN" ]; then
  DSN="${BACKUP_DSN:-}"
fi
if [ -z "$CONTAINER" ] && [ -z "$DSN" ]; then
  printf 'no target: pass --dsn URL, --container NAME, or set BACKUP_DSN.\n' >&2
  exit 2
fi
if [ -n "$CONTAINER" ] && [ -n "$DSN" ]; then
  printf 'pass --container or --dsn, not both.\n' >&2
  exit 2
fi

SCHEMA_ARGS=()
for s in ${SCHEMAS[@]+"${SCHEMAS[@]}"}; do SCHEMA_ARGS+=("--schema=$s"); done

if [ -n "$CONTAINER" ]; then
  run_sql() { docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -q -A -t "$@" </dev/null; }
  dump() { docker exec -i "$CONTAINER" pg_dump -U postgres -d "$DB" -Fc -Z 6 --no-owner --no-privileges ${SCHEMA_ARGS[@]+"${SCHEMA_ARGS[@]}"} </dev/null; }
else
  command -v pg_dump >/dev/null || { printf 'pg_dump not found on PATH\n' >&2; exit 2; }
  run_sql() { psql "$DSN" -q -A -t "$@" </dev/null; }
  dump() { pg_dump "$DSN" -Fc -Z 6 --no-owner --no-privileges ${SCHEMA_ARGS[@]+"${SCHEMA_ARGS[@]}"}; }
fi

# A dump is a full copy of the factory's books: it must never land in a directory the
# Worker serves or the build ships. Checked before mkdir, so a rejected path leaves no trace.
case "/$OUT/" in
  */preview/*|*/dist/*) printf 'refusing to write dumps under preview/ or dist/ (served publicly)\n' >&2; exit 2 ;;
esac
out_real=$(mkdir -p "$OUT" && cd "$OUT" && pwd)
repo_real=$(pwd)
for served in preview dist; do
  case "$out_real/" in
    "$repo_real/$served"/*) printf 'refusing to write dumps into %s/ (served publicly)\n' "$served" >&2; exit 2 ;;
  esac
done
chmod 700 "$out_real"

# PRODUCTION_DATABASE_URL in this workspace has pointed at a different project before, and a
# dump of the wrong project is silent data loss. So the target must look like this schema first.
identity=$(run_sql -c "
  select (to_regclass('public.profiles') is not null)::int
       + (to_regclass('public.inventory_transactions') is not null)::int
       + (to_regclass('public.employee_pay_terms') is not null)::int
       + (to_regclass('public.user_roles') is not null)::int
       + (to_regprocedure('public.rpc_my_permissions()') is not null)::int" 2>&1) || {
  printf 'cannot read the database:\n%s\n' "$identity" >&2
  exit 1
}
identity=$(printf '%s' "$identity" | tr -d '[:space:]')
if [ "$identity" != "5" ]; then
  printf 'this database does not look like Garment Factory System (identity %s/5).\n' "$identity" >&2
  printf 'check the connection string; pass --force only if you are certain.\n' >&2
  [ "$FORCE" = 1 ] || exit 1
  printf 'continuing because --force was given.\n' >&2
fi

stamp=$(date -u +%Y%m%d-%H%M%SZ)
base="$out_real/gfs-$stamp"
started=$(date +%s)

# Never echo the connection string: it carries the password.
if [ -n "$CONTAINER" ]; then
  target_label="container $CONTAINER, db $DB"
else
  target_label="$(printf '%s' "$DSN" | sed -E 's#://[^@/]*@#://***@#')"
fi
printf '== dumping %s ==\n' "$target_label"
umask 077
# Written to .part first: a failed dump must not leave a file that looks restorable.
if ! dump > "$base.dump.part"; then
  rm -f "$base.dump.part"
  printf 'pg_dump failed — no backup written\n' >&2
  exit 1
fi
mv "$base.dump.part" "$base.dump"
chmod 600 "$base.dump"
[ -s "$base.dump" ] || { rm -f "$base.dump"; printf 'dump is empty — aborting\n' >&2; exit 1; }

if [ -n "$CONTAINER" ]; then
  docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -q -f - < tools/db_manifest.sql > "$base.dump.manifest.txt"
else
  psql "$DSN" -q -f - < tools/db_manifest.sql > "$base.dump.manifest.txt"
fi
chmod 600 "$base.dump.manifest.txt"
(cd "$out_real" && sha256sum "$(basename "$base.dump")" > "$(basename "$base.dump").sha256")
chmod 600 "$base.dump.sha256"

tables=$(grep -c '^rows|' "$base.dump.manifest.txt" || true)
tables=${tables:-0}
printf '== done in %ss ==\n' "$(( $(date +%s) - started ))"
printf '   dump      %s (%s, %s tables)\n' "$base.dump" "$(du -h "$base.dump" | cut -f1)" "$tables"
printf '   manifest  %s.dump.manifest.txt\n' "$base"
printf '   checksum  %s.dump.sha256\n' "$base"
printf '   restore   tools/restore_db.sh --file %s.dump --dsn "$TARGET_DSN"   (or --container … --db <target>)\n' "$base"

if [ "$KEEP" -gt 0 ]; then
  for f in $(ls -1t "$out_real"/gfs-*.dump 2>/dev/null | tail -n +$((KEEP + 1))); do
    rm -f "$f" "$f.manifest.txt" "$f.sha256"
    printf '   pruned    %s (keeping the newest %s)\n' "$(basename "$f")" "$KEEP"
  done
fi
