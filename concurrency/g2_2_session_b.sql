-- g2_2_session_b.sql   G2.2 experiment 1 under REPEATABLE READ, session B
-- Run with: concurrency/run_experiment.sh 2   (session A: g2_2_session_a.sql,
-- which explains the experiment). Times are seconds after T0.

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
\! concurrency/wait_until.sh 1.5 B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT seats_remaining AS old FROM performance WHERE performance_id = :perf \gset
\echo 'B read seats_remaining =' :old '(snapshot taken now)'
\! concurrency/wait_until.sh 3 B
SELECT seats_remaining AS still_seen_by_b FROM performance WHERE performance_id = :perf;
\echo 'A committed 98 at t=2, but B''s snapshot still shows' :old
UPDATE performance SET seats_remaining = :old - 2 WHERE performance_id = :perf;
ROLLBACK;
\echo 'serialization failure: the application retries the whole transaction'
\! concurrency/wait_until.sh 4 B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT seats_remaining AS old FROM performance WHERE performance_id = :perf \gset
\echo 'B (retry) read seats_remaining =' :old
UPDATE performance SET seats_remaining = :old - 2 WHERE performance_id = :perf;
COMMIT;
