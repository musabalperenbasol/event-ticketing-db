#!/usr/bin/env bash
# Rebuilds the whole Ladin Tickets database (schema "ticket") from empty.
#
#   ./build.sh                 # database "ticketing"
#   ./build.sh my_database     # another database
#
# The database is created if it does not exist. Connection settings come from
# the usual libpq variables (PGHOST, PGPORT, PGUSER, PGPASSWORD).
# sql/08_checks.sql checks the stored data and fails the build if any rule is
# broken; sql/09_view_check_option.sql then shows (and checks) the changes the
# updatable view v_box_office_staff rejects, and sql/11_procedures_demo.sql
# runs the functions, procedures and the audit trigger, including the G1
# failures in the middle of a procedure; sql/20_tests.sql tests BR1-BR12
# (breaking and valid operations) and sql/21_security_tests.sql the allowed
# and denied actions of every role. All four roll everything back.
# Performance data (perf/generate_perf_data.sql) is NOT part of the build.

set -euo pipefail

DB="${1:-${PGDATABASE:-ticketing}}"
cd "$(dirname "$0")"

PSQL=(psql -X -q -v ON_ERROR_STOP=1)

FILES=(
  sql/00_reset.sql
  sql/01_schema.sql
  sql/02_functions.sql
  sql/03_triggers.sql
  sql/04_views.sql
  sql/05_security.sql
  sql/06_seed.sql
  sql/07_indexes.sql
  sql/08_checks.sql
  sql/09_view_check_option.sql
  sql/11_procedures_demo.sql
  sql/20_tests.sql
  sql/21_security_tests.sql
)

SECONDS=0

if ! "${PSQL[@]}" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$DB'" | grep -q 1; then
  echo "Creating database $DB"
  "${PSQL[@]}" -d postgres -c "CREATE DATABASE \"$DB\""
fi

for f in "${FILES[@]}"; do
  echo "Running $f"
  "${PSQL[@]}" -d "$DB" -f "$f"
done

echo "Build of database $DB finished in ${SECONDS} s"
