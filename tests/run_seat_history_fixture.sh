#!/usr/bin/env bash
# Negative test of the build's consistency checks (sql/08_checks.sql) on an
# isolated fixture database (default "ticketing_fixture"; the main database
# is not touched).
#
#   1. build the schema, functions and triggers into the fixture database;
#   2. load tests/seat_history_fixture.sql (4 seats, 1 booking) and run the
#      checks: every rule must PASS;
#   3. break one seat history row (tests/seat_history_break.sql);
#   4. run the checks again with -v fixture=1, and
#   5. once more exactly as the build runs them (size check on): both times
#      they must fail, name check 6 (BR6, current seat status = latest history
#      row) with 1 row and no other rule, and must not report the small
#      fixture as "sample data too small".
#
#   tests/run_seat_history_fixture.sh [database]
# Exit code 0 = test passed.

set -uo pipefail

DB="${1:-ticketing_fixture}"
cd "$(dirname "$0")/.."

PSQL=(psql -X -q -v ON_ERROR_STOP=1)

if ! "${PSQL[@]}" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$DB'" | grep -q 1; then
  "${PSQL[@]}" -d postgres -c "CREATE DATABASE \"$DB\"" || exit 1
fi

echo "== 1. schema, functions and triggers into database $DB"
for f in sql/00_reset.sql sql/01_schema.sql sql/02_functions.sql sql/03_triggers.sql \
         sql/04_views.sql sql/05_security.sql sql/07_indexes.sql tests/seat_history_fixture.sql; do
  "${PSQL[@]}" -d "$DB" -f "$f" || { echo "FAIL: $f did not run"; exit 1; }
done

echo "== 2. checks on the clean fixture (all rules must pass)"
if ! "${PSQL[@]}" -d "$DB" -v fixture=1 -f sql/08_checks.sql; then
  echo "FAIL: the clean fixture does not pass the checks"
  exit 1
fi

echo "== 3. one seat history row broken"
"${PSQL[@]}" -d "$DB" -f tests/seat_history_break.sql || exit 1

# expect_check_6 <title> [psql options]: the checks must fail with check 6 only.
expect_check_6() {
  local title="$1"; shift
  echo "== $title"
  local out status failed_checks
  out=$("${PSQL[@]}" -d "$DB" "$@" -f sql/08_checks.sql 2>&1)
  status=$?
  echo "$out"
  echo "(exit code of the checks: $status)"
  failed_checks=$(grep 'consistency checks failed' <<<"$out" | grep -oE 'check [0-9]+ "' | tr -d '"' | tr '\n' ',')
  if [[ $status -eq 0 ]]; then
    echo "FAIL: the checks accepted the broken history row"; exit 1
  elif grep -q 'sample data too small' <<<"$out"; then
    echo "FAIL: reported as a data volume error"; exit 1
  elif [[ "$failed_checks" != "check 6 ," ]] ||
       ! grep -q 'check 6 "BR6  current seat status = latest history row (status, holder, time)" (1 rows)' <<<"$out"; then
    echo "FAIL: expected only check 6 with 1 row, got: ${failed_checks:-none}"; exit 1
  fi
}

expect_check_6 "4. checks as in the fixture run (-v fixture=1)" -v fixture=1
expect_check_6 "5. checks as in the real build (size check on; the fixture is far too small)"

echo "PASS: the broken seat history row is reported as check 6 (BR6), 1 row, and nothing else; never as a data volume error"
