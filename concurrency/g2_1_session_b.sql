-- g2_1_session_b.sql   G2.1 lost update, session B (box office 2)
-- Run with: concurrency/run_experiment.sh 1   (session A: g2_1_session_a.sql,
-- which also explains the four parts). Times are seconds after T0.

\set ON_ERROR_STOP 0
\if :{?t0}
\else
\echo 'start with -v t0=<common start, Unix seconds>: see concurrency/run_experiment.sh'
\quit
\endif
\setenv T0 :t0
SET search_path = ticket;
SELECT p.performance_id AS perf,
       max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 6) AS seat_a6,
       (SELECT booking_id FROM booking WHERE booking_code = 'B-990912') AS booking_b
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id AND sc.section_code = 'PAR'
JOIN seat s ON s.section_id = sc.section_id
WHERE p.performance_code = 'P-990901'
GROUP BY p.performance_id \gset
\set ECHO queries

\echo '=== Part 1: READ COMMITTED, read and write back -> lost update'
SET session_replication_role = replica;
\! concurrency/wait_until.sh 1.5 B
BEGIN;
SELECT seats_remaining AS old FROM performance WHERE performance_id = :perf \gset
\echo 'B read seats_remaining =' :old
\! concurrency/wait_until.sh 3 B
UPDATE performance SET seats_remaining = :old - 2 WHERE performance_id = :perf;
COMMIT;

\echo '=== Part 2: fix 1, SELECT ... FOR UPDATE'
\! concurrency/wait_until.sh 6.5 B
BEGIN;
SELECT seats_remaining AS old FROM performance WHERE performance_id = :perf FOR UPDATE \gset
\! concurrency/wait_until.sh 0 B
\echo 'B read seats_remaining =' :old '(had to wait for A''s COMMIT)'
\! concurrency/wait_until.sh 8 B
UPDATE performance SET seats_remaining = :old - 2 WHERE performance_id = :perf;
COMMIT;

\echo '=== Part 3: fix 2, one atomic UPDATE ... WHERE (3 seats left, each session wants 2)'
\! concurrency/wait_until.sh 11.5 B
BEGIN;
UPDATE performance SET seats_remaining = seats_remaining - 2
WHERE performance_id = :perf AND seats_remaining >= 2
RETURNING seats_remaining;
\! concurrency/wait_until.sh 0 B
\echo 'UPDATE 0: after A''s COMMIT the condition was checked again on the new row (1 seat left), so B gets no seats instead of overselling'
COMMIT;

\echo '=== Part 4: the real schema, triggers on: holding a seat = a seat_status_history row'
\! concurrency/wait_until.sh 15.5 B
SET session_replication_role = origin;
\! concurrency/wait_until.sh 17 B
BEGIN;
INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, reason)
VALUES (:perf, :seat_a6, 'HELD', :booking_b, 'G2.1 part 4, session B');
\! concurrency/wait_until.sh 0 B
\echo 'B waited: trigger 1 updates the performance row (seats_remaining - 1), which A has locked until its COMMIT'
\! concurrency/wait_until.sh 19 B
COMMIT;
