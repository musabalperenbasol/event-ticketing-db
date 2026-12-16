#!/usr/bin/env bash
# wait_until.sh OFFSET LABEL
# Used by the session scripts (\! concurrency/wait_until.sh 2 A): sleeps until
# T0 + OFFSET seconds (T0 = common start time in Unix seconds, set by the
# session script with \setenv T0), then prints "[LABEL t=X.X s]", so both
# sessions follow the same timeline and the output shows when each step ran.
# OFFSET 0 does not wait: it only prints the current time (after a statement
# that had to wait for a lock).
set -euo pipefail
: "${T0:?T0 (common start time) is not set}"
exec perl -MTime::HiRes=time,sleep -e '
  my ($t0, $off, $label) = @ARGV;
  my $d = $t0 + $off - time;
  sleep($d) if $off > 0 && $d > 0;
  printf("[%s t=%4.1f s]\n", $label, time - $t0);
' "$T0" "$1" "$2"
