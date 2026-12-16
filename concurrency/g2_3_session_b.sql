-- g2_3_session_b.sql   G2.3 deadlock, session B
-- Run with: concurrency/run_experiment.sh 3   (session A: g2_3_session_a.sql,
-- which explains both parts). Times are seconds after T0.

\set ON_ERROR_STOP 0
\if :{?t0}
\else
\echo 'start with -v t0=<common start, Unix seconds>: see concurrency/run_experiment.sh'
\quit
\endif
\setenv T0 :t0
SET search_path = ticket;
SELECT p.performance_id AS perf,
       max(s.seat_id) FILTER (WHERE s.seat_number = 1) AS a1,
       max(s.seat_id) FILTER (WHERE s.seat_number = 2) AS a2,
       max(s.seat_id) FILTER (WHERE s.seat_number = 3) AS a3,
       max(s.seat_id) FILTER (WHERE s.seat_number = 4) AS a4,
       (SELECT booking_id FROM booking WHERE booking_code = 'B-990914') AS bk_part1,
       (SELECT booking_id FROM booking WHERE booking_code = 'B-990916') AS bk_part2
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id AND sc.section_code = 'PAR'
JOIN seat s ON s.section_id = sc.section_id AND s.row_label = 'A'
WHERE p.performance_code = 'P-990901'
GROUP BY p.performance_id \gset
\set ECHO queries
\set VERBOSITY default

\echo '=== Part 1: seats locked in opposite order -> deadlock'
\! concurrency/wait_until.sh 1.5 B
BEGIN;
SELECT seat_label(seat_id) AS seat, status FROM performance_seat
WHERE performance_id = :perf AND seat_id = :a2 FOR UPDATE;
\! concurrency/wait_until.sh 2.5 B
SELECT seat_label(seat_id) AS seat, status FROM performance_seat
WHERE performance_id = :perf AND seat_id = :a1 FOR UPDATE;
\! concurrency/wait_until.sh 0 B
\if :ERROR
\echo 'B was chosen as the deadlock victim: its transaction is aborted'
ROLLBACK;
\else
INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, reason)
VALUES (:perf, :a1, 'HELD', :bk_part1, 'G2.3 part 1, session B'),
       (:perf, :a2, 'HELD', :bk_part1, 'G2.3 part 1, session B');
COMMIT;
\endif

\echo '=== Part 2: seats locked in seat_id order -> no deadlock'
\! concurrency/wait_until.sh 6.5 B
\echo 'B asks for A-4 and A-3 (opposite order); hold_seats locks them in seat_id order'
CALL hold_seats(:bk_part2, ARRAY[:a4, :a3]);
\! concurrency/wait_until.sh 0 B
\echo 'B waited for A''s COMMIT on PAR A-3 (its first lock), then found it HELD: a clear error, no deadlock'
