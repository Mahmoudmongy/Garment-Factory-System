#!/usr/bin/env bash
# Rehearses the whole backup/restore pair against the local container: dump the seeded
# database, restore it into a scratch database, and require an identical manifest. Run this
# after any change to the schema or to tools/backup_db.sh; it is the evidence that the
# procedure still works, not the promise that it does.
#
# Usage: tools/run_backup_restore_local.sh [--keep]   (--keep leaves the dump in backups/drill)
# Needs the container built by tools/run_db_tests_local.sh --keep.
set -uo pipefail
cd "$(dirname "$0")/.."

CONTAINER=gfspg
SOURCE_DB=postgres
TARGET_DB=restore_check
KEEP=0
[ "${1:-}" = "--keep" ] && KEEP=1

if ! docker ps --format '{{.Names}}' | grep -qx "$CONTAINER"; then
  printf 'container %s is not running. Build it first:\n  sudo tools/run_db_tests_local.sh --keep\n' "$CONTAINER" >&2
  exit 1
fi

if [ "$KEEP" = 1 ]; then OUT="backups/drill"; else OUT=$(mktemp -d); fi
trap '[ "$KEEP" = 1 ] || rm -rf "$OUT"' EXIT

echo "== 1/3 backup =="
bash tools/backup_db.sh --container "$CONTAINER" --db "$SOURCE_DB" --out "$OUT" || exit 1
dump=$(ls -1t "$OUT"/gfs-*.dump | head -1)

echo "== 2/3 restore into a scratch database =="
bash tools/restore_db.sh --file "$dump" --container "$CONTAINER" --db "$TARGET_DB" --force || exit 1

echo "== 3/3 second restore over a dirty target must be refused =="
if bash tools/restore_db.sh --file "$dump" --container "$CONTAINER" --db "$TARGET_DB" >/dev/null 2>&1; then
  echo "FAIL: restoring over a populated database was allowed"
  exit 1
fi
echo "   ok   a populated target is refused without --force"

echo
echo "BACKUP/RESTORE DRILL PASSED — $dump"
[ "$KEEP" = 1 ] && echo "dump kept in $OUT"
