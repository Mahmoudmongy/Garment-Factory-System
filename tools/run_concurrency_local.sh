#!/usr/bin/env bash
# Proves the "no oversell" claims in docs/ARCHITECTURE.md §9 against a real
# Postgres. Starts N parallel psql sessions that all decide whether the same
# balance has room, and checks the aggregate outcome.
#
# Usage:
#   tools/run_db_tests_local.sh --keep          # once, to create the container
#   tools/run_concurrency_local.sh              # against that container
#   tools/run_concurrency_local.sh --dsn URL    # against any Postgres
#
# Every race here was a real bug: before the locks in 0028_balance_locks.sql,
# 20 parallel stock issues of 10 against 100 on hand produced 17 successes and
# left the balance at -70, and 8 parallel credit notes of 100 left an invoice
# that owed 100 credited twice over.
set -uo pipefail
cd "$(dirname "$0")/.."

CONTAINER=gfspg
DSN=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dsn) DSN="${2:?--dsn needs a value}"; shift 2 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ -n "$DSN" ]; then
  PSQL=(psql "$DSN" -q)
  SESSION=(psql "$DSN" -q -A -t)
else
  PSQL=(docker exec -i "$CONTAINER" psql -U postgres -q)
  SESSION=(docker exec -i "$CONTAINER" psql -U postgres -q -A -t)
fi

# Fail with the connection error rather than a page of confusing check
# failures: every check below would fail the same way and none would say why.
if ! err=$("${PSQL[@]}" -A -t -c "select 1" 2>&1); then
  printf 'cannot reach the database:\n%s\n' "$err" >&2
  exit 1
fi

fails=0
say() { printf '%s\n' "$*"; }
check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then say "   ok   $1 ($3)"
  else say "   FAIL $1 (expected $2, got $3)"; fails=$((fails+1)); fi
}

# race <fixture> <session file> <attempts> -> prints one outcome per session.
# The sessions are released together by a wall-clock barrier, because psql
# startup jitter is wide enough to hide the race otherwise.
race() {
  local fixture=$1 session=$2 n=$3 i t0 dir
  # Piped on stdin, not -f: in docker mode psql runs inside the container,
  # where the repo is not mounted, so a path would not resolve.
  "${PSQL[@]}" -v ON_ERROR_STOP=1 -f - < "$fixture" >/dev/null \
    || { say "fixture failed: $fixture"; exit 1; }
  t0=$(date -d '+4 seconds' '+%Y-%m-%d %H:%M:%S.%N' 2>/dev/null || date -v+4S '+%Y-%m-%d %H:%M:%S')
  dir=$(mktemp -d)
  for i in $(seq 1 "$n"); do
    {
      printf "select pg_sleep(greatest(0, extract(epoch from timestamp '%s' - clock_timestamp())));\n" "$t0"
      cat "$session"
    } | "${SESSION[@]}" -f - 2>&1 | grep -o 'RESULT [A-Z]*' > "$dir/$i" &
  done
  wait
  cat "$dir"/* 2>/dev/null
  rm -rf "$dir"
}

say "== stock race: 20 x issue 10 against 100 on hand =="
out=$(race supabase/tests/006_stock_issue_race.sql \
          supabase/tests/006_stock_issue_race.session.sql 20)
check "exactly 10 succeed" 10 "$(grep -c '^RESULT OK$' <<<"$out")"
check "exactly 10 refused for lack of stock" 10 "$(grep -c '^RESULT BLOCKED$' <<<"$out")"
# Cast to int: numeric renders as 0.000, which would not equal "0".
onhand=$("${PSQL[@]}" -A -t -c "select coalesce(sum(case when direction='in' then quantity else -quantity end),0)::int
  from public.inventory_transactions
 where item_id='cccccccc-0000-0000-0000-000000000001' and ownership='factory'")
check "balance never went negative (exactly the 100 was consumed)" 0 "$onhand"

say "== credit note race: 8 x credit 100 against 100 still owed =="
out=$(race supabase/tests/005_credit_note_race.sql \
          supabase/tests/005_credit_note_race.session.sql 8)
check "exactly 1 credit note lands" 1 "$(grep -c '^RESULT OK$' <<<"$out")"
check "exactly 7 refused as over the amount due" 7 "$(grep -c '^RESULT BLOCKED$' <<<"$out")"
credited=$("${PSQL[@]}" -A -t -c "select coalesce(sum(amount),0)::int
  from public.credit_notes
 where invoice_id='40000000-0000-0000-0000-000000000001' and status='active'")
check "invoice was never credited more than it owed" 100 "$credited"

say "== customer receipt void vs account withdrawal race =="
if [ -n "$DSN" ]; then
  python3 tools/test_concurrent_customer_payment_void.py --dsn "$DSN" || exit 1
else
  python3 tools/test_concurrent_customer_payment_void.py --container "$CONTAINER" --db postgres || exit 1
fi

say "== fund check race: 2 x withdraw 40,000 against 50,000 on hand =="
# Two is enough to expose it and keeps the window tight; with 20 sessions the
# first one usually commits before the rest read, which hides the defect.
out=$(race supabase/tests/008_fund_check_race.sql \
          supabase/tests/008_fund_check_race.session.sql 2)
check "exactly 1 withdrawal is accepted" 1 "$(grep -c '^RESULT OK$' <<<"$out")"
check "exactly 1 refused for lack of funds" 1 "$(grep -c '^RESULT BLOCKED$' <<<"$out")"
# Cast to int: numeric renders as 0.000, which would not equal "0".
funds=$("${PSQL[@]}" -A -t -c "select (coalesce(a.opening_balance,0)
    + coalesce((select sum(case when t.direction='in' then t.amount else -t.amount end)
                  from public.financial_transactions t where t.account_id = a.id), 0))::int
  from public.financial_accounts a
 where a.id = '99990000-0000-0000-0000-000000000001'")
check "the account never went overdrawn (exactly the 40,000 left)" 10000 "$funds"

say ""
if [ $fails -eq 0 ]; then
  say "CONCURRENCY: all checks passed"
else
  say "CONCURRENCY: $fails check(s) FAILED"; exit 1
fi
