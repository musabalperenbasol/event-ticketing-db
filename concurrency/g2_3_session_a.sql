-- g2_3_session_a.sql   G2.3 deadlock, session A
-- Run with: concurrency/run_experiment.sh 3   (session B: g2_3_session_b.sql)
--
-- Two sessions hold the same two seats of P-990901 for different bookings.
-- Holding a seat locks its current-status row (performance_seat) first, to
-- check that it is AVAILABLE, then writes the HELD history row.
--   Part 1  opposite order: A locks PAR A-1 then A-2, B locks A-2 then A-1.
--           Each waits for the other -> PostgreSQL detects the deadlock
--           (after deadlock_timeout = 1 s) and aborts one transaction
--           (SQLSTATE 40P01); the other one goes on and holds both seats.
--   Part 2  consistent order: every session locks seats in seat_id order.
--           A locks PAR A-3 then A-4. B calls hold_seats with the seats in
--           the opposite order (A-4, A-3), but the procedure sorts them and
--           locks A-3 first, so B simply waits for A, then finds A-3 HELD and
--           stops with a clear message. No deadlock is possible.
-- Triggers are on (real schema). Times are seconds after the common start T0.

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
       (SELECT booking_id FROM booking WHERE booking_code = 'B-990913') AS bk_part1,
       (SELECT booking_id FROM booking WHERE booking_code = 'B-990915') AS bk_part2
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id AND sc.section_code = 'PAR'
JOIN seat s ON s.section_id = sc.section_id AND s.row_label = 'A'
WHERE p.performance_code = 'P-990901'
GROUP BY p.performance_id \gset
\set ECHO queries
\set VERBOSITY default

\echo '=== Part 1: seats locked in opposite order -> deadlock'
\! concurrency/wait_until.sh 1 A
BEGIN;
SELECT seat_label(seat_id) AS seat, status FROM performance_seat
WHERE performance_id = :perf AND seat_id = :a1 FOR UPDATE;
\! concurrency/wait_until.sh 2 A
SELECT seat_label(seat_id) AS seat, status FROM performance_seat
WHERE performance_id = :perf AND seat_id = :a2 FOR UPDATE;
\! concurrency/wait_until.sh 0 A
\if :ERROR
\echo 'A was chosen as the deadlock victim: its transaction is aborted'
ROLLBACK;
\else
INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, reason)
VALUES (:perf, :a1, 'HELD', :bk_part1, 'G2.3 part 1, session A'),
       (:perf, :a2, 'HELD', :bk_part1, 'G2.3 part 1, session A');
COMMIT;
\endif
\! concurrency/wait_until.sh 5 A
SELECT seat_label(ps.seat_id) AS seat, ps.status, b.booking_code
FROM performance_seat ps LEFT JOIN booking b ON b.booking_id = ps.held_by_booking_id
WHERE ps.performance_id = :perf AND ps.seat_id IN (:a1, :a2) ORDER BY ps.seat_id;

\echo '=== Part 2: seats locked in seat_id order -> no deadlock'
\! concurrency/wait_until.sh 6 A
BEGIN;
SELECT seat_label(seat_id) AS seat, status FROM performance_seat
WHERE performance_id = :perf AND seat_id = :a3 FOR UPDATE;
\! concurrency/wait_until.sh 7 A
SELECT seat_label(seat_id) AS seat, status FROM performance_seat
WHERE performance_id = :perf AND seat_id = :a4 FOR UPDATE;
INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, reason)
VALUES (:perf, :a3, 'HELD', :bk_part2, 'G2.3 part 2, session A'),
       (:perf, :a4, 'HELD', :bk_part2, 'G2.3 part 2, session A');
\! concurrency/wait_until.sh 8 A
COMMIT;
\! concurrency/wait_until.sh 10 A
SELECT seat_label(ps.seat_id) AS seat, ps.status, b.booking_code
FROM performance_seat ps LEFT JOIN booking b ON b.booking_id = ps.held_by_booking_id
WHERE ps.performance_id = :perf AND ps.seat_id IN (:a3, :a4) ORDER BY ps.seat_id;
