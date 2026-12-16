-- g2_2_session_a.sql   G2.2 experiment 1 under REPEATABLE READ, session A
-- Run with: concurrency/run_experiment.sh 2   (session B: g2_2_session_b.sql)
--
-- The same read-and-write-back of seats_remaining as G2.1 part 1, but both
-- transactions are REPEATABLE READ. B's UPDATE targets a row that A changed
-- and committed after B's snapshot was taken: PostgreSQL does not let B
-- overwrite it and raises a serialization error (SQLSTATE 40001). B rolls
-- back and retries the whole transaction, now reading A's value: no update
-- is lost. Triggers are off (replica) as in G2.1 parts 1-3, because the
-- naive application writes the derived column directly.
-- Times are seconds after the common start T0.

\set ON_ERROR_STOP 0
\if :{?t0}
\else
\echo 'start with -v t0=<common start, Unix seconds>: see concurrency/run_experiment.sh'
\quit
\endif
\setenv T0 :t0
SET search_path = ticket;
SELECT performance_id AS perf FROM performance WHERE performance_code = 'P-990901' \gset
\set ECHO queries
\set VERBOSITY default

SET session_replication_role = replica;
UPDATE performance SET seats_remaining = 100 WHERE performance_id = :perf;
\! concurrency/wait_until.sh 1 A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT seats_remaining AS old FROM performance WHERE performance_id = :perf \gset
\echo 'A read seats_remaining =' :old
\! concurrency/wait_until.sh 2 A
UPDATE performance SET seats_remaining = :old - 2 WHERE performance_id = :perf;
COMMIT;
\! concurrency/wait_until.sh 6 A
SELECT seats_remaining AS after_both FROM performance WHERE performance_id = :perf;
\echo '100 - 2 - 2 = 96: B''s first attempt failed and its retry read 98'
