#!/usr/bin/env bash
# Runs one concurrency experiment of Part G2 with two real psql sessions.
#
#   concurrency/run_experiment.sh 1            # G2.1 lost update
#   concurrency/run_experiment.sh 2            # G2.2 repeatable read
#   concurrency/run_experiment.sh 3            # G2.3 deadlock
#   concurrency/run_experiment.sh 4            # G2.4 write skew (promo code)
#   concurrency/run_experiment.sh all
#
# Each run builds a fresh database (default ticketing_lab, never the main
# database: the experiments commit changes and some switch triggers off),
# loads concurrency/g2_setup.sql, and starts session A and session B at the
# same moment. Both scripts wait for fixed times after the common start T0
# (pg_sleep-like waits in concurrency/wait_until.sh), so the steps interleave
# the same way on every run. The output of each session is written to
# concurrency/output/g2_N_session_a.txt and ..._b.txt.
#
# By hand, in two terminals in the repository folder (after ./build.sh
# ticketing_lab and psql -d ticketing_lab -f concurrency/g2_setup.sql):
#   T0=$(( $(date +%s) + 10 ))       # the same number in both terminals
#   psql -X -d ticketing_lab -v t0=$T0 -f concurrency/g2_1_session_a.sql
#   psql -X -d ticketing_lab -v t0=$T0 -f concurrency/g2_1_session_b.sql
# The session scripts need a superuser (SET session_replication_role).

set -euo pipefail
cd "$(dirname "$0")/.."

N="${1:?which experiment: 1, 2, 3, 4 or all}"
DB="${2:-ticketing_lab}"
if [ "$DB" = "ticketing" ]; then
  echo "refusing to run the experiments in the main database ticketing" >&2
  exit 1
fi

if [ "$N" = "all" ]; then
  for i in 1 2 3 4; do "$0" "$i" "$DB"; done
  exit 0
fi

echo "== G2.$N: building $DB"
log=$(mktemp)
if ! ./build.sh "$DB" > "$log" 2>&1; then
  cat "$log"; rm -f "$log"; exit 1
fi
rm -f "$log"
LC_ALL=C psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -f concurrency/g2_setup.sql

T0=$(( $(date +%s) + 2 ))
out=concurrency/output
LC_ALL=C psql -X -d "$DB" -v t0="$T0" -f "concurrency/g2_${N}_session_a.sql" > "$out/g2_${N}_session_a.txt" 2>&1 &
pid_a=$!
LC_ALL=C psql -X -d "$DB" -v t0="$T0" -f "concurrency/g2_${N}_session_b.sql" > "$out/g2_${N}_session_b.txt" 2>&1 &
pid_b=$!
wait "$pid_a" "$pid_b"

for s in a b; do
  echo "---------------- session $(echo "$s" | tr a-z A-Z) ($out/g2_${N}_session_${s}.txt)"
  cat "$out/g2_${N}_session_${s}.txt"
done
