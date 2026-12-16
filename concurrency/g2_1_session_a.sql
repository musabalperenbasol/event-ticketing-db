-- g2_1_session_a.sql   G2.1 lost update, session A (box office 1)
-- Run with: concurrency/run_experiment.sh 1   (session B: g2_1_session_b.sql)
--
-- Two box-office sessions read seats_remaining of P-990901 and write back
-- "old - 2" (two seats each).
--   Part 1  READ COMMITTED, read then write back      -> one update is lost
--   Part 2  fix 1: SELECT ... FOR UPDATE              -> B waits, reads A's value
--   Part 3  fix 2: one atomic UPDATE ... WHERE that checks the condition
--   Part 4  the real schema: trigger 1 changes seats_remaining itself
-- In parts 1-3 the sessions write seats_remaining directly, as a naive
-- application would. The schema forbids that (seats_remaining is derived
-- data, guarded by a trigger), so these parts switch the triggers off with
-- session_replication_role = replica. Part 4 switches them on again.
-- Times are seconds after the common start T0 (concurrency/wait_until.sh).

\set ON_ERROR_STOP 0
\if :{?t0}
\else
\echo 'start with -v t0=<common start, Unix seconds>: see concurrency/run_experiment.sh'
\quit
\endif
\setenv T0 :t0
SET search_path = ticket;
SELECT p.performance_id AS perf,
       max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 5) AS seat_a5,
       (SELECT booking_id FROM booking WHERE booking_code = 'B-990911') AS booking_a
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id AND sc.section_code = 'PAR'
JOIN seat s ON s.section_id = sc.section_id
WHERE p.performance_code = 'P-990901'
GROUP BY p.performance_id \gset
\set ECHO queries

\echo '=== Part 1: READ COMMITTED, read and write back -> lost update'
SET session_replication_role = replica;
UPDATE performance SET seats_remaining = 100 WHERE performance_id = :perf;
\! concurrency/wait_until.sh 1 A
BEGIN;
SELECT seats_remaining AS old FROM performance WHERE performance_id = :perf \gset
\echo 'A read seats_remaining =' :old
\! concurrency/wait_until.sh 2 A
UPDATE performance SET seats_remaining = :old - 2 WHERE performance_id = :perf;
COMMIT;
\! concurrency/wait_until.sh 4 A
SELECT seats_remaining AS after_both FROM performance WHERE performance_id = :perf;
\echo 'two sessions took 2 seats each from 100: it must be 96'

\echo '=== Part 2: fix 1, SELECT ... FOR UPDATE'
\! concurrency/wait_until.sh 5 A
UPDATE performance SET seats_remaining = 100 WHERE performance_id = :perf;
\! concurrency/wait_until.sh 6 A
BEGIN;
SELECT seats_remaining AS old FROM performance WHERE performance_id = :perf FOR UPDATE \gset
\echo 'A read seats_remaining =' :old '(row now locked by A)'
\! concurrency/wait_until.sh 7 A
UPDATE performance SET seats_remaining = :old - 2 WHERE performance_id = :perf;
COMMIT;
\! concurrency/wait_until.sh 9 A
SELECT seats_remaining AS after_both FROM performance WHERE performance_id = :perf;

\echo '=== Part 3: fix 2, one atomic UPDATE ... WHERE (3 seats left, each session wants 2)'
\! concurrency/wait_until.sh 10 A
UPDATE performance SET seats_remaining = 3 WHERE performance_id = :perf;
\! concurrency/wait_until.sh 11 A
BEGIN;
UPDATE performance SET seats_remaining = seats_remaining - 2
WHERE performance_id = :perf AND seats_remaining >= 2
RETURNING seats_remaining;
\! concurrency/wait_until.sh 12 A
COMMIT;
\! concurrency/wait_until.sh 14 A
SELECT seats_remaining AS after_both FROM performance WHERE performance_id = :perf;

\echo '=== Part 4: the real schema, triggers on: holding a seat = a seat_status_history row'
\! concurrency/wait_until.sh 15 A
UPDATE performance
SET seats_remaining = (SELECT count(*) FROM performance_seat
                       WHERE performance_id = :perf AND status = 'AVAILABLE')
WHERE performance_id = :perf;
SET session_replication_role = origin;
SELECT seats_remaining AS before_part_4 FROM performance WHERE performance_id = :perf;
\! concurrency/wait_until.sh 16 A
BEGIN;
INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, reason)
VALUES (:perf, :seat_a5, 'HELD', :booking_a, 'G2.1 part 4, session A');
\! concurrency/wait_until.sh 18 A
COMMIT;
\! concurrency/wait_until.sh 20 A
SELECT p.seats_remaining,
       (SELECT count(*) FROM performance_seat ps
        WHERE ps.performance_id = p.performance_id AND ps.status = 'AVAILABLE') AS available_seats
FROM performance p WHERE p.performance_id = :perf;
\echo 'both holds counted: 2 less than before part 4, and equal to the AVAILABLE seats'
