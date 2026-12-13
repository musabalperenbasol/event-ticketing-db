-- 11_procedures_demo.sql
-- Demonstration of the functions, procedures and the audit trigger of
-- 02_functions.sql / 03_triggers.sql, and of G1: a procedure that fails in
-- the middle leaves no partial change behind.
--
-- The sample data ends on 10 Dec 2026, but the procedures work with now()
-- (hold of 10 minutes, doors open 3 hours before the start). So the script
-- first creates two performances of event E-029 in hall ESK01-H2 that start
-- 2 hours and 1 day from now, with their seat maps opened a day ago. All of
-- it runs in one transaction that is rolled back at the end: the data stays
-- as the seed left it, and the script can run at any date.
--
--   1. seat_map, promo_uses_left
--   2. hold_seats -> payment -> confirm_booking            (booking B-990001)
--   3. check_in_ticket, and a second check-in of the same ticket (rejected)
--   4. move_booking to the performance of tomorrow          (booking B-990001)
--   5. trigger 4: price and contract-term changes in audit_log
--   6. G1 a: hold_seats fails at its 3rd seat, after 2 seats were held
--   7. G1 b: move_booking fails at its 2nd new seat, after the old seats were
--      released and the 1st new seat was sold
--   8. G1 c (issue #5): a booking attempt that redeems a promo code and then
--      fails in hold_seats; the same start and end queries show that the
--      seat map and the promo code's uses are unchanged
--
-- The calls that must fail run with ON_ERROR_ROLLBACK (psql puts a savepoint
-- before each statement), so their real error message is printed and the
-- script goes on. The history_id sequence is not transactional: the ids a
-- failed call used are not given back, which shows that the procedure did
-- write rows before it failed. If a check of this script does not hold, it
-- raises an error and the build fails.

SET search_path = ticket;
\set ON_ERROR_ROLLBACK on
\set fail 'DO $$ BEGIN RAISE EXCEPTION ''11_procedures_demo: a check of the demo failed (see above)''; END $$;'

BEGIN;

-- ---------------------------------------------------------------------------
-- Set-up: two performances of E-029 (75 min) in ESK01-H2, price list, seat
-- maps opened yesterday, one customer.
-- ---------------------------------------------------------------------------
INSERT INTO performance (performance_code, event_id, hall_id, starts_at, ends_at)
SELECT v.code, e.event_id, h.hall_id, v.starts_at, v.starts_at + make_interval(mins => e.duration_min)
FROM event e, hall h,
     (VALUES ('P-990001', date_trunc('minute', now()) + interval '2 hours'),
             ('P-990002', date_trunc('minute', now()) + interval '1 day')) v(code, starts_at)
WHERE e.event_code = 'E-029' AND h.hall_code = 'ESK01-H2';

INSERT INTO price_list (performance_id, category_code, price)
SELECT p.performance_id, c.category_code, c.price
FROM performance p,
     (VALUES ('VIP', 900.00), ('CAT1', 600.00), ('CAT2', 400.00)) c(category_code, price)
WHERE p.performance_code IN ('P-990001', 'P-990002');

INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, reason)
SELECT p.performance_id, s.seat_id, 'AVAILABLE', now() - interval '1 day', 'sales opened'
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id
JOIN seat s ON s.section_id = sc.section_id
WHERE p.performance_code IN ('P-990001', 'P-990002')
ORDER BY p.performance_id, s.seat_id;

SELECT
  (SELECT performance_id FROM performance WHERE performance_code = 'P-990001') AS p1,
  (SELECT performance_id FROM performance WHERE performance_code = 'P-990002') AS p2,
  (SELECT min(customer_id) FROM customer) AS cust,
  (SELECT staff_id FROM staff WHERE staff_no = 'S-034') AS door
\gset

-- seat ids by label: :a1 = PAR A-1 etc. (the same labels in both performances)
SELECT
  max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 1) AS a1,
  max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 2) AS a2,
  max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 5) AS a5,
  max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 6) AS a6,
  max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 7) AS a7,
  max(s.seat_id) FILTER (WHERE s.row_label = 'A' AND s.seat_number = 8) AS a8,
  max(s.seat_id) FILTER (WHERE s.row_label = 'B' AND s.seat_number = 1) AS b1,
  max(s.seat_id) FILTER (WHERE s.row_label = 'B' AND s.seat_number = 2) AS b2,
  max(s.seat_id) FILTER (WHERE s.row_label = 'B' AND s.seat_number = 4) AS b4,
  max(s.seat_id) FILTER (WHERE s.row_label = 'B' AND s.seat_number = 5) AS b5,
  max(s.seat_id) FILTER (WHERE s.row_label = 'C' AND s.seat_number = 1) AS c1,
  max(s.seat_id) FILTER (WHERE s.row_label = 'C' AND s.seat_number = 2) AS c2
FROM seat s
JOIN section sc ON sc.section_id = s.section_id
JOIN hall h ON h.hall_id = sc.hall_id
WHERE h.hall_code = 'ESK01-H2' AND sc.section_code = 'PAR'
\gset

-- ---------------------------------------------------------------------------
\echo '== 1. seat_map(P-990001), first seats of each section, and promo_uses_left'
-- ---------------------------------------------------------------------------
SELECT * FROM seat_map(:p1) WHERE row_label = 'A' AND seat_number <= 2;

SELECT code, max_redemptions, promo_uses_left(promo_code_id) AS uses_left
FROM promo_code ORDER BY code LIMIT 4;

-- ---------------------------------------------------------------------------
\echo '== 2. B-990001: hold PAR A-1, A-2 -> pay -> confirm'
-- ---------------------------------------------------------------------------
INSERT INTO booking (booking_code, customer_id, performance_id, channel)
VALUES ('B-990001', :cust, :p1, 'ONLINE'), ('B-990002', :cust, :p1, 'ONLINE'),
       ('B-990003', :cust, :p1, 'ONLINE'), ('B-990004', :cust, :p1, 'ONLINE'),
       ('B-990005', :cust, :p2, 'ONLINE');
SELECT
  (SELECT booking_id FROM booking WHERE booking_code = 'B-990001') AS bk1,
  (SELECT booking_id FROM booking WHERE booking_code = 'B-990002') AS bk2,
  (SELECT booking_id FROM booking WHERE booking_code = 'B-990003') AS bk3,
  (SELECT booking_id FROM booking WHERE booking_code = 'B-990004') AS bk4,
  (SELECT booking_id FROM booking WHERE booking_code = 'B-990005') AS bk5
\gset

CALL hold_seats(:bk1, ARRAY[:a1, :a2]);
SELECT booking_code, status, total_amount FROM booking WHERE booking_id = :bk1;

INSERT INTO payment (booking_id, amount, method, reference)
SELECT booking_id, total_amount, 'CARD', 'AUTH-990001' FROM booking WHERE booking_id = :bk1;
CALL confirm_booking(:bk1);

SELECT b.booking_code, b.status, seat_label(bl.seat_id) AS seat, bl.unit_price, ps.status AS seat_status
FROM booking b
JOIN booking_line bl ON bl.booking_id = b.booking_id
JOIN performance_seat ps ON ps.performance_id = b.performance_id AND ps.seat_id = bl.seat_id
WHERE b.booking_id = :bk1 ORDER BY bl.line_no;

-- ---------------------------------------------------------------------------
\echo '== 3. B-990002: hold PAR C-1, C-2, pay, confirm, check in line 1 at G1 (door staff S-034)'
-- ---------------------------------------------------------------------------
CALL hold_seats(:bk2, ARRAY[:c1, :c2]);
INSERT INTO payment (booking_id, amount, method, reference)
SELECT booking_id, total_amount, 'CARD', 'AUTH-990002' FROM booking WHERE booking_id = :bk2;
CALL confirm_booking(:bk2);
CALL check_in_ticket(:bk2, 1, 'G1', :door);

SELECT b.booking_code, b.status, ci.line_no, ci.gate, st.staff_no
FROM booking b JOIN check_in ci ON ci.booking_id = b.booking_id JOIN staff st ON st.staff_id = ci.door_staff_id
WHERE b.booking_id = :bk2;

\echo '-- the same ticket again, at gate G2: must be rejected (expected error below)'
\set ON_ERROR_STOP off
CALL check_in_ticket(:bk2, 1, 'G2', :door);
\set ON_ERROR_STOP on
\if :ERROR
\else
  :fail
\endif

-- ---------------------------------------------------------------------------
\echo '== 4. move B-990001 to P-990002 (tomorrow), PAR A-1, A-2 -> PAR B-1, B-2'
-- ---------------------------------------------------------------------------
CALL move_booking(:bk1, :p2, ARRAY[:b1, :b2]);

SELECT b.booking_code, b.status, p.performance_code, seat_label(bl.seat_id) AS seat,
       bl.unit_price, ps.status AS seat_status, b.total_amount
FROM booking b
JOIN performance p ON p.performance_id = b.performance_id
JOIN booking_line bl ON bl.booking_id = b.booking_id
JOIN performance_seat ps ON ps.performance_id = b.performance_id AND ps.seat_id = bl.seat_id
WHERE b.booking_id = :bk1 ORDER BY bl.line_no;

SELECT seat_label(seat_id) AS old_seat, status FROM performance_seat
WHERE performance_id = :p1 AND seat_id IN (:a1, :a2) ORDER BY seat_id;

SELECT (SELECT performance_id FROM booking WHERE booking_id = :bk1) = :p2
   AND (SELECT count(*) FROM performance_seat WHERE performance_id = :p1 AND seat_id IN (:a1, :a2) AND status = 'AVAILABLE') = 2
   AND (SELECT count(*) FROM performance_seat WHERE performance_id = :p2 AND seat_id IN (:b1, :b2)
          AND status = 'SOLD' AND held_by_booking_id = :bk1) = 2 AS ok \gset
\if :ok
\else
  :fail
\endif

-- ---------------------------------------------------------------------------
\echo '== 5. trigger 4: a price change and a contract-term change go to audit_log'
-- ---------------------------------------------------------------------------
UPDATE price_list SET price = 650.00 WHERE performance_id = :p1 AND category_code = 'CAT1';
UPDATE organizer SET commission_rate = commission_rate + 1
WHERE organizer_id = (SELECT organizer_id FROM event WHERE event_code = 'E-029');
UPDATE organizer SET phone = phone              -- no contract term changed: not logged
WHERE organizer_id = (SELECT organizer_id FROM event WHERE event_code = 'E-029');

SELECT table_name, operation, row_key, old_data, new_data, changed_by
FROM audit_log ORDER BY audit_id;

-- the line prices of B-990001 are not changed by the new price (BR4)
SELECT booking_code, total_amount FROM booking WHERE booking_id = :bk1;

-- ---------------------------------------------------------------------------
\echo '== 6. G1 a: B-990003 holds PAR A-5, A-6, C-1; C-1 is SOLD (B-990002)'
-- ---------------------------------------------------------------------------
-- Seats are taken in seat_id order: A-5 and A-6 are held (2 lines, 2 history
-- rows) before C-1 is found SOLD.
SELECT (SELECT count(*) FROM booking_line WHERE booking_id = :bk3)              AS lines_before,
       (SELECT seats_remaining FROM performance WHERE performance_id = :p1)     AS seats_remaining_before,
       (SELECT last_value FROM seat_status_history_history_id_seq)              AS last_history_id_before
\gset
\echo '-- expected error below'
\set ON_ERROR_STOP off
CALL hold_seats(:bk3, ARRAY[:a5, :a6, :c1]);
\set ON_ERROR_STOP on
\if :ERROR
\else
  :fail
\endif

SELECT :lines_before AS lines_before,
       (SELECT count(*) FROM booking_line WHERE booking_id = :bk3) AS lines_after,
       :seats_remaining_before AS seats_remaining_before,
       (SELECT seats_remaining FROM performance WHERE performance_id = :p1) AS seats_remaining_after,
       (SELECT count(*) FROM seat_status_history WHERE booking_id = :bk3) AS history_rows_of_booking,
       (SELECT last_value FROM seat_status_history_history_id_seq) - :last_history_id_before
         AS history_ids_used_and_undone,
       (SELECT string_agg(seat_label(seat_id) || ' ' || status, ', ' ORDER BY seat_id)
        FROM performance_seat WHERE performance_id = :p1 AND seat_id IN (:a5, :a6)) AS seats_a5_a6;

SELECT (SELECT count(*) FROM booking_line WHERE booking_id = :bk3) = :lines_before
   AND (SELECT seats_remaining FROM performance WHERE performance_id = :p1) = :seats_remaining_before
   AND NOT EXISTS (SELECT FROM seat_status_history WHERE booking_id = :bk3)
   AND (SELECT count(*) FROM performance_seat WHERE performance_id = :p1
          AND seat_id IN (:a5, :a6) AND status = 'AVAILABLE') = 2
   AND (SELECT last_value FROM seat_status_history_history_id_seq) - :last_history_id_before = 2 AS ok \gset
\if :ok
\echo 'G1 a: PASS - 2 seats were held inside the call, nothing of it is left'
\else
  :fail
\endif

-- ---------------------------------------------------------------------------
\echo '== 7. G1 b: B-990004 (P-990001, PAR A-7, A-8, confirmed) moves to P-990002, PAR B-4, B-5;'
\echo '           B-5 is HELD there by B-990005'
-- ---------------------------------------------------------------------------
CALL hold_seats(:bk4, ARRAY[:a7, :a8]);
INSERT INTO payment (booking_id, amount, method, reference)
SELECT booking_id, total_amount, 'CARD', 'AUTH-990004' FROM booking WHERE booking_id = :bk4;
CALL confirm_booking(:bk4);
CALL hold_seats(:bk5, ARRAY[:b5]);

-- Steps of the move: A-7, A-8 SOLD -> AVAILABLE (2 history rows), booking ->
-- P-990002, B-4 AVAILABLE -> SOLD (1 history row), then B-5 is found HELD.
SELECT (SELECT last_value FROM seat_status_history_history_id_seq) AS last_history_id_before \gset
\echo '-- expected error below'
\set ON_ERROR_STOP off
CALL move_booking(:bk4, :p2, ARRAY[:b4, :b5]);
\set ON_ERROR_STOP on
\if :ERROR
\else
  :fail
\endif

SELECT b.booking_code, b.status, p.performance_code,
       string_agg(seat_label(bl.seat_id) || ' ' || ps.status, ', ' ORDER BY bl.line_no) AS seats,
       (SELECT status FROM performance_seat WHERE performance_id = :p2 AND seat_id = :b4) AS new_seat_b4,
       (SELECT last_value FROM seat_status_history_history_id_seq) - :last_history_id_before
         AS history_ids_used_and_undone
FROM booking b
JOIN performance p ON p.performance_id = b.performance_id
JOIN booking_line bl ON bl.booking_id = b.booking_id
JOIN performance_seat ps ON ps.performance_id = b.performance_id AND ps.seat_id = bl.seat_id
WHERE b.booking_id = :bk4
GROUP BY b.booking_code, b.status, p.performance_code;

SELECT (SELECT performance_id FROM booking WHERE booking_id = :bk4) = :p1
   AND (SELECT count(*) FROM performance_seat WHERE performance_id = :p1
          AND seat_id IN (:a7, :a8) AND status = 'SOLD' AND held_by_booking_id = :bk4) = 2
   AND (SELECT array_agg(seat_id ORDER BY line_no) FROM booking_line WHERE booking_id = :bk4) = ARRAY[:a7, :a8]
   AND (SELECT status FROM performance_seat WHERE performance_id = :p2 AND seat_id = :b4) = 'AVAILABLE'
   AND (SELECT last_value FROM seat_status_history_history_id_seq) - :last_history_id_before = 3 AS ok \gset
\if :ok
\echo 'G1 b: PASS - 2 old seats released and 1 new seat sold inside the call, nothing of it is left'
\else
  :fail
\endif

-- ---------------------------------------------------------------------------
\echo '== 8. G1 c (issue #5): a failed booking with a promo code leaves the seat map'
\echo '           of P-990001 and the uses of the promo code as they were'
-- ---------------------------------------------------------------------------
-- One booking attempt of B-990003 in one statement: redeem promo code DEMO990
-- (3 uses), then hold PAR A-5, A-6 and C-1. C-1 is SOLD (B-990002), so the
-- hold fails after A-5 and A-6 were held, and the redemption fails with it.
-- The start and end queries below are the same; the end must equal the start.
INSERT INTO promo_code (code, description, discount_pct, valid_from, valid_to, max_redemptions)
VALUES ('DEMO990', 'demo code for G1 c', 10, now() - interval '1 day', now() + interval '1 day', 3);

SELECT set_config('demo.a5', :'a5', true), set_config('demo.a6', :'a6', true),
       set_config('demo.c1', :'c1', true) \gset

\echo '-- start: the seats of the attempt in seat_map(P-990001)'
SELECT seat_id, section_code, row_label, seat_number, status, price
FROM seat_map(:p1) WHERE seat_id IN (:a5, :a6, :c1) ORDER BY seat_id;

\echo '-- start: whole seat map of P-990001 (fingerprint of every seat, status and price) and promo DEMO990'
SELECT count(*) AS seats,
       count(*) FILTER (WHERE status = 'AVAILABLE') AS available,
       count(*) FILTER (WHERE status = 'HELD') AS held,
       count(*) FILTER (WHERE status = 'SOLD') AS sold,
       md5(string_agg(seat_id || ':' || status || ':' || price, ',' ORDER BY seat_id)) AS seat_map_md5,
       (SELECT promo_uses_left(promo_code_id) FROM promo_code WHERE code = 'DEMO990') AS demo990_uses_left,
       (SELECT count(*) FROM promo_redemption pr JOIN promo_code pc USING (promo_code_id)
        WHERE pc.code = 'DEMO990') AS demo990_redemptions
FROM seat_map(:p1) \gset start_
\echo '   seats' :start_seats ', available' :start_available ', held' :start_held ', sold' :start_sold
\echo '   seat map md5' :start_seat_map_md5
\echo '   DEMO990 uses left' :start_demo990_uses_left ', redemptions' :start_demo990_redemptions

\echo '-- the failed attempt (expected notice, then error below)'
\set ON_ERROR_STOP off
DO $$
DECLARE
  v_bk  integer := (SELECT booking_id FROM booking WHERE booking_code = 'B-990003');
  v_pc  integer := (SELECT promo_code_id FROM promo_code WHERE code = 'DEMO990');
BEGIN
  INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (v_bk, v_pc);
  RAISE NOTICE 'inside the attempt: DEMO990 redeemed, uses left %', promo_uses_left(v_pc);
  CALL hold_seats(v_bk, ARRAY[current_setting('demo.a5')::int, current_setting('demo.a6')::int,
                              current_setting('demo.c1')::int]);
END
$$;
\set ON_ERROR_STOP on
\if :ERROR
\else
  :fail
\endif

\echo '-- end: the same queries'
SELECT seat_id, section_code, row_label, seat_number, status, price
FROM seat_map(:p1) WHERE seat_id IN (:a5, :a6, :c1) ORDER BY seat_id;

SELECT count(*) AS seats,
       count(*) FILTER (WHERE status = 'AVAILABLE') AS available,
       count(*) FILTER (WHERE status = 'HELD') AS held,
       count(*) FILTER (WHERE status = 'SOLD') AS sold,
       md5(string_agg(seat_id || ':' || status || ':' || price, ',' ORDER BY seat_id)) AS seat_map_md5,
       (SELECT promo_uses_left(promo_code_id) FROM promo_code WHERE code = 'DEMO990') AS demo990_uses_left,
       (SELECT count(*) FROM promo_redemption pr JOIN promo_code pc USING (promo_code_id)
        WHERE pc.code = 'DEMO990') AS demo990_redemptions
FROM seat_map(:p1) \gset end_
\echo '   seats' :end_seats ', available' :end_available ', held' :end_held ', sold' :end_sold
\echo '   seat map md5' :end_seat_map_md5
\echo '   DEMO990 uses left' :end_demo990_uses_left ', redemptions' :end_demo990_redemptions

SELECT :'start_seat_map_md5' = :'end_seat_map_md5'
   AND :start_available = :end_available AND :start_held = :end_held AND :start_sold = :end_sold
   AND :start_demo990_uses_left = 3 AND :end_demo990_uses_left = 3
   AND :end_demo990_redemptions = 0
   AND (SELECT total_amount FROM booking WHERE booking_code = 'B-990003') = 0 AS ok \gset
\if :ok
\echo 'G1 c: PASS - seat map and promo uses at the end are the same as at the start'
\else
  :fail
\endif

ROLLBACK;
