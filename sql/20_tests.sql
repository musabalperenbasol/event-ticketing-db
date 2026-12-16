-- 20_tests.sql
-- Tests of the business rules BR1-BR12. Every rule has at least one test
-- that tries to break it (it must be rejected with the rule's own message)
-- and tests of valid operations (they must be accepted, and the stored state
-- afterwards must be right).
--
-- Everything runs in ONE transaction that is rolled back at the end, so the
-- data stays as the seed left it and the file can be run again at any time:
--     psql -d ticketing -f sql/20_tests.sql
-- The build runs it too; a failed test raises an error and stops the build.
--
-- Like sql/11_procedures_demo.sql, the tests create their own performances
-- of event E-029 in hall ESK01-H2, relative to now() (the procedures check
-- the 10-minute hold and the start time against now()):
--   P-990101  starts in 2 hours   (doors already open: check-in possible)
--   P-990102  starts tomorrow     (target of move_booking)
--   P-990103  starts in 2 days    (no bookings: deleted in the BR10 test)
-- now() is the start time of the transaction, so it does not move during the
-- tests; an expired hold is simulated by moving hold_started_at back.
--
-- Helpers (created in the transaction, rolled back with it):
--   t_breaks(br, test, sql, expected text [, role])
--       runs sql (as role, if given); PASS if it fails with a message that
--       contains the expected text, otherwise the test FAILS (error).
--   t_valid(br, test, sql [, role])     PASS if sql runs without error.
--   t_state(br, test, condition)        PASS if the condition is true.
-- The failing statement of t_breaks runs in a nested block (savepoint), so
-- only it is undone and the next test starts from the state before it.

SET search_path = ticket;
\set VERBOSITY terse

BEGIN;

CREATE TEMP TABLE t_result (
  n        serial PRIMARY KEY,
  br       text NOT NULL,
  kind     text NOT NULL,          -- breaks | valid | state
  test     text NOT NULL,
  outcome  text NOT NULL,
  detail   text
) ON COMMIT DROP;

CREATE FUNCTION t_breaks(p_br text, p_test text, p_sql text, p_expect text, p_role text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_msg  text;
BEGIN
  BEGIN
    IF p_role IS NOT NULL THEN
      EXECUTE format('SET LOCAL ROLE %I', p_role);
    END IF;
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
  END;
  RESET ROLE;
  IF v_msg IS NULL THEN
    RAISE EXCEPTION 'FAIL [%] %: accepted, but it must be rejected with "%"', p_br, p_test, p_expect;
  ELSIF position(p_expect IN v_msg) = 0 THEN
    RAISE EXCEPTION 'FAIL [%] %: rejected with "%", expected "%"', p_br, p_test, v_msg, p_expect;
  END IF;
  INSERT INTO t_result (br, kind, test, outcome, detail) VALUES (p_br, 'breaks', p_test, 'PASS', v_msg);
END;
$$;

CREATE FUNCTION t_valid(p_br text, p_test text, p_sql text, p_role text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_msg  text;
BEGIN
  BEGIN
    IF p_role IS NOT NULL THEN
      EXECUTE format('SET LOCAL ROLE %I', p_role);
    END IF;
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
  END;
  RESET ROLE;
  IF v_msg IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL [%] %: rejected with "%", but it is valid', p_br, p_test, v_msg;
  END IF;
  INSERT INTO t_result (br, kind, test, outcome, detail) VALUES (p_br, 'valid', p_test, 'PASS', 'accepted');
END;
$$;

CREATE FUNCTION t_state(p_br text, p_test text, p_condition text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_ok  boolean;
BEGIN
  EXECUTE 'SELECT (' || p_condition || ')' INTO v_ok;
  IF v_ok IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL [%] %: condition is %: %', p_br, p_test, coalesce(v_ok::text, 'NULL'), p_condition;
  END IF;
  INSERT INTO t_result (br, kind, test, outcome, detail) VALUES (p_br, 'state', p_test, 'PASS', p_condition);
END;
$$;

-- ---------------------------------------------------------------------------
-- Set-up: three performances of E-029 in ESK01-H2, price lists, seat maps
-- opened a day ago, promo codes for the tests, 9 bookings (all HELD, empty).
-- ---------------------------------------------------------------------------
INSERT INTO performance (performance_code, event_id, hall_id, starts_at, ends_at)
SELECT v.code, e.event_id, h.hall_id, v.starts_at, v.starts_at + make_interval(mins => e.duration_min)
FROM event e, hall h,
     (VALUES ('P-990101', date_trunc('minute', now()) + interval '2 hours'),
             ('P-990102', date_trunc('minute', now()) + interval '1 day'),
             ('P-990103', date_trunc('minute', now()) + interval '2 days')) v(code, starts_at)
WHERE e.event_code = 'E-029' AND h.hall_code = 'ESK01-H2';

INSERT INTO price_list (performance_id, category_code, price)
SELECT p.performance_id, c.category_code, c.price
FROM performance p,
     (VALUES ('VIP', 900.00), ('CAT1', 600.00), ('CAT2', 400.00)) c(category_code, price)
WHERE p.performance_code IN ('P-990101', 'P-990102', 'P-990103');

INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, reason)
SELECT p.performance_id, s.seat_id, 'AVAILABLE', now() - interval '1 day', 'sales opened'
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id
JOIN seat s ON s.section_id = sc.section_id
WHERE p.performance_code IN ('P-990101', 'P-990102', 'P-990103')
ORDER BY p.performance_id, s.seat_id;

INSERT INTO promo_code (code, description, discount_pct, valid_from, valid_to, max_redemptions)
VALUES ('TEST990', 'test: 10 %, one use',    10, now() - interval '1 day',  now() + interval '1 day',  1),
       ('TEST991', 'test: 20 %',             20, now() - interval '1 day',  now() + interval '1 day',  5),
       ('OLD990',  'test: ended yesterday',  15, now() - interval '30 days', now() - interval '1 day', 5);

SELECT
  (SELECT performance_id FROM performance WHERE performance_code = 'P-990101') AS p1,
  (SELECT performance_id FROM performance WHERE performance_code = 'P-990102') AS p2,
  (SELECT performance_id FROM performance WHERE performance_code = 'P-990103') AS p3,
  (SELECT min(customer_id) FROM customer) AS cust,
  (SELECT staff_id FROM staff WHERE staff_no = 'S-034') AS door,
  (SELECT promo_code_id FROM promo_code WHERE code = 'TEST990') AS promo1,
  (SELECT promo_code_id FROM promo_code WHERE code = 'TEST991') AS promo2,
  (SELECT promo_code_id FROM promo_code WHERE code = 'OLD990') AS promo_old,
  -- a performance of another event that has not started (for BR7)
  (SELECT min(p.performance_id) FROM performance p JOIN event e USING (event_id)
   WHERE e.event_code <> 'E-029' AND p.starts_at > now()) AS p_other
\gset

-- seat ids: PAR (CAT1) A-1 .. A-8, B-1, B-2, C-5; VIP (VIP) A-1
SELECT
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 1) AS a1,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 2) AS a2,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 3) AS a3,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 4) AS a4,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 5) AS a5,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 6) AS a6,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 7) AS a7,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 8) AS a8,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'B' AND s.seat_number = 1) AS b1,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'B' AND s.seat_number = 2) AS b2,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'C' AND s.seat_number = 5) AS c5,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'VIP' AND s.row_label = 'A' AND s.seat_number = 1) AS v1
FROM seat s
JOIN section sc ON sc.section_id = s.section_id
JOIN hall h ON h.hall_id = sc.hall_id
WHERE h.hall_code = 'ESK01-H2'
\gset

INSERT INTO booking (booking_code, customer_id, performance_id, channel)
SELECT 'B-9901' || lpad(i::text, 2, '0'), :cust, :p1, 'ONLINE' FROM generate_series(1, 9) i;

SELECT
  max(booking_id) FILTER (WHERE booking_code = 'B-990101') AS bk1,
  max(booking_id) FILTER (WHERE booking_code = 'B-990102') AS bk2,
  max(booking_id) FILTER (WHERE booking_code = 'B-990103') AS bk3,
  max(booking_id) FILTER (WHERE booking_code = 'B-990104') AS bk4,
  max(booking_id) FILTER (WHERE booking_code = 'B-990105') AS bk5,
  max(booking_id) FILTER (WHERE booking_code = 'B-990106') AS bk6,
  max(booking_id) FILTER (WHERE booking_code = 'B-990107') AS bk7,
  max(booking_id) FILTER (WHERE booking_code = 'B-990108') AS bk8,
  max(booking_id) FILTER (WHERE booking_code = 'B-990109') AS bk9
FROM booking WHERE booking_code LIKE 'B-9901%'
\gset

-- The tests print nothing; a FAIL stops the script with its message.
\o /dev/null

-- ===========================================================================
-- BR1  one current status per seat and performance; never held or sold
--      twice; seats_remaining never negative
-- ===========================================================================
SELECT t_valid('BR1', 'B-990101 holds PAR A-1, A-2 of P-990101',
  format('CALL hold_seats(%s, ARRAY[%s, %s])', :bk1, :a1, :a2));
SELECT t_state('BR1', 'A-1 and A-2 are HELD by B-990101, seats_remaining = AVAILABLE count',
  format($q$(SELECT count(*) FROM performance_seat WHERE performance_id = %1$s AND seat_id IN (%2$s, %3$s)
                AND status = 'HELD' AND held_by_booking_id = %4$s) = 2
         AND (SELECT seats_remaining FROM performance WHERE performance_id = %1$s)
           = (SELECT count(*) FROM performance_seat WHERE performance_id = %1$s AND status = 'AVAILABLE')$q$,
         :p1, :a1, :a2, :bk1));
SELECT t_breaks('BR1', 'B-990102 holds PAR A-1, already HELD by B-990101',
  format('CALL hold_seats(%s, ARRAY[%s])', :bk2, :a1),
  'is HELD, not AVAILABLE');
SELECT t_breaks('BR1', 'the same seat twice in one hold',
  format('CALL hold_seats(%s, ARRAY[%s, %s])', :bk2, :a3, :a3),
  'appear more than once');
SELECT t_breaks('BR1', 'a second current-status row for PAR A-1',
  format($q$INSERT INTO performance_seat (performance_id, seat_id, status) VALUES (%s, %s, 'AVAILABLE')$q$, :p1, :a1),
  'derived data');
SELECT t_breaks('BR1', 'seats_remaining set by hand to -1',
  format('UPDATE performance SET seats_remaining = -1 WHERE performance_id = %s', :p1),
  'derived data');

-- ===========================================================================
-- BR2  confirm only with >= 1 line, within 10 minutes, every seat HELD by
--      the booking; confirmation makes the seats SOLD
-- ===========================================================================
SELECT t_breaks('BR2', 'confirm B-990102 without any ticket',
  format('CALL confirm_booking(%s)', :bk2),
  'has no tickets');
SELECT t_valid('BR2', 'B-990103 holds PAR A-3',
  format('CALL hold_seats(%s, ARRAY[%s])', :bk3, :a3));
UPDATE booking SET hold_started_at = now() - interval '11 minutes' WHERE booking_id = :bk3;
SELECT t_breaks('BR2', 'confirm B-990103 11 minutes after its hold started',
  format('CALL confirm_booking(%s)', :bk3),
  'it can no longer be confirmed');
SELECT t_breaks('BR2', 'confirm B-990101 with nothing paid',
  format('CALL confirm_booking(%s)', :bk1),
  'is paid in full');
SELECT t_breaks('BR2', 'set B-990102 CONFIRMED directly, without any ticket',
  format($q$UPDATE booking SET status = 'CONFIRMED', confirmed_at = now() WHERE booking_id = %s$q$, :bk2),
  'has no lines');
SELECT t_valid('BR2', 'pay B-990101 in full and confirm it',
  format($q$INSERT INTO payment (booking_id, amount, method, reference)
            SELECT booking_id, total_amount, 'CARD', 'T-990101' FROM booking WHERE booking_id = %1$s;
            CALL confirm_booking(%1$s)$q$, :bk1));
SELECT t_state('BR2', 'B-990101 is CONFIRMED and PAR A-1, A-2 are SOLD to it',
  format($q$(SELECT status FROM booking WHERE booking_id = %1$s) = 'CONFIRMED'
         AND (SELECT count(*) FROM performance_seat WHERE performance_id = %2$s
                AND seat_id IN (%3$s, %4$s) AND status = 'SOLD' AND held_by_booking_id = %1$s) = 2$q$,
         :bk1, :p1, :a1, :a2));

-- ===========================================================================
-- BR3  HELD -> CONFIRMED -> CHECKED_IN; EXPIRED only from HELD (after the
--      hold); CANCELLED from HELD or CONFIRMED; a ticket checked in once
-- ===========================================================================
SELECT t_breaks('BR3', 'B-990102 HELD expires before its 10 minutes are over',
  format($q$UPDATE booking SET status = 'EXPIRED', closed_at = now() WHERE booking_id = %s$q$, :bk2),
  'has not run out yet');
SELECT t_valid('BR3', 'B-990103 (hold ran out) expires; PAR A-3 is released',
  format($q$UPDATE booking SET status = 'EXPIRED', closed_at = now() WHERE booking_id = %s$q$, :bk3));
SELECT t_state('BR3', 'PAR A-3 is AVAILABLE again',
  format($q$(SELECT status FROM performance_seat WHERE performance_id = %s AND seat_id = %s) = 'AVAILABLE'$q$, :p1, :a3));
SELECT t_breaks('BR3', 'B-990103 EXPIRED -> HELD',
  format($q$UPDATE booking SET status = 'HELD', closed_at = NULL WHERE booking_id = %s$q$, :bk3),
  'cannot move from EXPIRED to HELD');
SELECT t_breaks('BR3', 'check in a ticket of HELD booking B-990102',
  format($q$CALL check_in_ticket(%s, 1, 'G1', %s)$q$, :bk2, :door),
  'only CONFIRMED or CHECKED_IN bookings');
SELECT t_breaks('BR3', 'box_office_clerk sets B-990101 CHECKED_IN by hand, without a check-in',
  format($q$UPDATE booking SET status = 'CHECKED_IN' WHERE booking_id = %s$q$, :bk1),
  'becomes CHECKED_IN only by its first check-in', 'box_office_clerk');
SELECT t_valid('BR3', 'check in line 1 of B-990101 at G1',
  format($q$CALL check_in_ticket(%s, 1, 'G1', %s)$q$, :bk1, :door));
SELECT t_state('BR3', 'the first check-in moved B-990101 to CHECKED_IN',
  format($q$(SELECT status FROM booking WHERE booking_id = %s) = 'CHECKED_IN'$q$, :bk1));
-- Second check-in of the same ticket (lecturer issue #6): the state after the
-- first check-in is saved here, every second attempt must be rejected, and
-- afterwards the first check_in row and the booking must be exactly as saved.
SELECT md5(ci::text) AS first_ci_md5, ci.gate AS first_ci_gate, ci.checked_in_at AS first_ci_at
FROM check_in ci WHERE ci.booking_id = :bk1 AND ci.line_no = 1
\gset
SELECT md5(b::text) AS bk1_md5 FROM booking b WHERE b.booking_id = :bk1
\gset
SELECT t_breaks('BR3', 'check in line 1 of B-990101 again, at G2',
  format($q$CALL check_in_ticket(%s, 1, 'G2', %s)$q$, :bk1, :door),
  'was already checked in at gate G1');
SELECT t_breaks('BR3', 'door_staff checks in line 1 of B-990101 again, at G1',
  format($q$CALL check_in_ticket(%s, 1, 'G1', %s)$q$, :bk1, :door),
  'was already checked in at gate G1', 'door_staff');
SELECT t_breaks('BR3', 'a second check_in row for line 1 (primary key)',
  format($q$INSERT INTO check_in (booking_id, line_no, door_staff_id, gate) VALUES (%s, 1, %s, 'G3')$q$, :bk1, :door),
  'duplicate key value violates unique constraint "check_in_pkey"');
SELECT t_state('BR3', 'after the rejected second check-ins line 1 of B-990101 has exactly one check_in row, unchanged (G1, same time and staff)',
  format($q$(SELECT count(*) FROM check_in WHERE booking_id = %1$s AND line_no = 1) = 1
         AND (SELECT md5(ci::text) = %2$L AND ci.gate = %3$L AND ci.checked_in_at = %4$L::timestamptz
                AND ci.door_staff_id = %5$s
              FROM check_in ci WHERE ci.booking_id = %1$s AND ci.line_no = 1)
         AND (SELECT count(*) FROM check_in WHERE booking_id = %1$s) = 1$q$,
         :bk1, :'first_ci_md5', :'first_ci_gate', :'first_ci_at', :door));
SELECT t_state('BR3', 'after the rejected second check-ins B-990101 is still CHECKED_IN, its row unchanged, its seats still SOLD to it',
  format($q$(SELECT status = 'CHECKED_IN' AND md5(b::text) = %2$L FROM booking b WHERE b.booking_id = %1$s)
         AND (SELECT count(*) FROM performance_seat WHERE performance_id = %3$s
                AND seat_id IN (%4$s, %5$s) AND status = 'SOLD' AND held_by_booking_id = %1$s) = 2$q$,
         :bk1, :'bk1_md5', :p1, :a1, :a2));
SELECT t_breaks('BR3', 'B-990101 CHECKED_IN -> CONFIRMED',
  format($q$UPDATE booking SET status = 'CONFIRMED' WHERE booking_id = %s$q$, :bk1),
  'cannot move from CHECKED_IN to CONFIRMED');
SELECT t_breaks('BR3', 'B-990101 CHECKED_IN -> CANCELLED',
  format($q$UPDATE booking SET status = 'CANCELLED', closed_at = now() WHERE booking_id = %s$q$, :bk1),
  'cannot move from CHECKED_IN to CANCELLED');

-- ===========================================================================
-- BR4  a line keeps the price of booking time
-- ===========================================================================
SELECT t_valid('BR4', 'CAT1 price of P-990101 goes from 600.00 to 700.00',
  format($q$UPDATE price_list SET price = 700.00 WHERE performance_id = %s AND category_code = 'CAT1'$q$, :p1));
SELECT t_state('BR4', 'the lines of B-990101 still cost 600.00, its total is unchanged (1464.00)',
  format($q$(SELECT array_agg(unit_price::numeric ORDER BY line_no) FROM booking_line WHERE booking_id = %1$s) = ARRAY[600.00, 600.00]
         AND (SELECT total_amount FROM booking WHERE booking_id = %1$s) = 1464.00$q$, :bk1));
SELECT t_valid('BR4', 'B-990109 holds PAR A-7 after the change',
  format('CALL hold_seats(%s, ARRAY[%s])', :bk9, :a7));
SELECT t_state('BR4', 'the new line costs the new price 700.00',
  format($q$(SELECT unit_price FROM booking_line WHERE booking_id = %s) = 700.00$q$, :bk9));
SELECT t_breaks('BR4', 'change the price of line 1 of B-990101 to 1.00 by hand',
  format('UPDATE booking_line SET unit_price = 1.00 WHERE booking_id = %s AND line_no = 1', :bk1),
  'was fixed at booking time');
-- (a direct INSERT, to test only the price: hold_seats would also hold the seat)
SELECT t_valid('BR4', 'a line of B-990109 for VIP A-1 inserted with unit_price 1.00 (the price list wins)',
  format('INSERT INTO booking_line (booking_id, seat_id, unit_price) VALUES (%s, %s, 1.00)', :bk9, :v1));
SELECT t_state('BR4', 'the new line costs the VIP price 900.00, not 1.00',
  format($q$(SELECT unit_price FROM booking_line WHERE booking_id = %s AND seat_id = %s) = 900.00$q$, :bk9, :v1));

-- ===========================================================================
-- BR5  promo code: only inside its period, at most max_redemptions times,
--      one code per booking
-- ===========================================================================
SELECT t_breaks('BR5', 'a promo code that ends before it starts',
  $q$INSERT INTO promo_code (code, description, discount_pct, valid_from, valid_to, max_redemptions)
     VALUES ('BAD990', 'test', 10, now(), now() - interval '1 day', 5)$q$,
  'promo_code_period_ck');
SELECT t_valid('BR5', 'B-990105 holds PAR A-4 and redeems TEST990 (10 %, one use)',
  format($q$CALL hold_seats(%1$s, ARRAY[%2$s]);
            INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (%1$s, %3$s)$q$, :bk5, :a4, :promo1));
SELECT t_state('BR5', 'total of B-990105 = (700.00 - 70.00 + 10.00) * 1.20 = 768.00, TEST990 has 0 uses left',
  format($q$(SELECT total_amount FROM booking WHERE booking_id = %s) = 768.00
         AND promo_uses_left(%s) = 0$q$, :bk5, :promo1));
SELECT t_breaks('BR5', 'B-990106 redeems TEST990, whose only use is taken',
  format('INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (%s, %s)', :bk6, :promo1),
  'has been used 1 times; its limit is 1');
SELECT t_breaks('BR5', 'B-990106 redeems OLD990, which ended yesterday',
  format('INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (%s, %s)', :bk6, :promo_old),
  'is valid from');
SELECT t_breaks('BR5', 'B-990105 redeems a second code (TEST991)',
  format('INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (%s, %s)', :bk5, :promo2),
  'promo_redemption_pkey');
SELECT t_breaks('BR5', 'a promo code for the CHECKED_IN booking B-990101',
  format('INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (%s, %s)', :bk1, :promo2),
  'can only be added to a HELD booking');

-- ===========================================================================
-- BR6  every change is a history row; current status = latest history row;
--      seats_remaining = AVAILABLE seats
-- ===========================================================================
SELECT t_valid('BR6', 'block PAR C-5 of P-990101, then unblock it',
  format($q$INSERT INTO seat_status_history (performance_id, seat_id, new_status, reason) VALUES (%1$s, %2$s, 'BLOCKED', 'test: camera');
            INSERT INTO seat_status_history (performance_id, seat_id, new_status, reason) VALUES (%1$s, %2$s, 'AVAILABLE', 'test: camera gone')$q$,
         :p1, :c5));
SELECT t_breaks('BR6', 'change the current status of PAR C-5 directly',
  format($q$UPDATE performance_seat SET status = 'BLOCKED' WHERE performance_id = %s AND seat_id = %s$q$, :p1, :c5),
  'derived data');
SELECT t_breaks('BR6', 'SOLD seat PAR A-1 -> BLOCKED',
  format($q$INSERT INTO seat_status_history (performance_id, seat_id, new_status) VALUES (%s, %s, 'BLOCKED')$q$, :p1, :a1),
  'status change SOLD -> BLOCKED is not allowed');
SELECT t_breaks('BR6', 'a history row whose old_status is out of date (AVAILABLE, the seat is SOLD)',
  format($q$INSERT INTO seat_status_history (performance_id, seat_id, old_status, new_status) VALUES (%s, %s, 'AVAILABLE', 'BLOCKED')$q$, :p1, :a1),
  'status changed in the meantime');
SELECT t_breaks('BR6', 'rewrite a history row',
  format($q$UPDATE seat_status_history SET new_status = 'BLOCKED' WHERE performance_id = %s AND seat_id = %s$q$, :p1, :a1),
  'seat_status_history is insert-only');
SELECT t_breaks('BR6', 'delete a history row',
  format('DELETE FROM seat_status_history WHERE performance_id = %s AND seat_id = %s', :p1, :c5),
  'seat_status_history is insert-only');
SELECT t_state('BR6', 'for every seat of P-990101: current status = latest history row; seats_remaining = AVAILABLE count',
  format($q$NOT EXISTS (
            SELECT 1 FROM performance_seat ps
            JOIN LATERAL (SELECT h.new_status FROM seat_status_history h
                          WHERE h.performance_id = ps.performance_id AND h.seat_id = ps.seat_id
                          ORDER BY h.changed_at DESC, h.history_id DESC LIMIT 1) last ON true
            WHERE ps.performance_id = %1$s AND last.new_status <> ps.status)
         AND (SELECT seats_remaining FROM performance WHERE performance_id = %1$s)
           = (SELECT count(*) FROM performance_seat WHERE performance_id = %1$s AND status = 'AVAILABLE')
         AND (SELECT count(*) FROM seat_status_history WHERE performance_id = %1$s AND seat_id = %2$s) = 3$q$,
         :p1, :c5));

-- ===========================================================================
-- BR7  move a confirmed booking within its event, same categories, all or
--      nothing, prices unchanged
-- ===========================================================================
SELECT t_valid('BR7', 'B-990108 holds PAR A-5, A-6 (700.00 each, total 1704.00), pays and is confirmed',
  format($q$CALL hold_seats(%1$s, ARRAY[%2$s, %3$s]);
            INSERT INTO payment (booking_id, amount, method, reference)
            SELECT booking_id, total_amount, 'CARD', 'T-990108' FROM booking WHERE booking_id = %1$s;
            CALL confirm_booking(%1$s)$q$, :bk8, :a5, :a6));
SELECT t_breaks('BR7', 'move B-990108 to a performance of another event',
  format('CALL move_booking(%s, %s, ARRAY[%s, %s])', :bk8, :p_other, :b1, :b2),
  'a booking moves only within its event');
SELECT t_breaks('BR7', 'move B-990108 with a VIP seat for a CAT1 ticket',
  format('CALL move_booking(%s, %s, ARRAY[%s, %s])', :bk8, :p2, :b1, :v1),
  'must be of the same category');
SELECT t_breaks('BR7', 'move B-990108 with one new seat for two tickets',
  format('CALL move_booking(%s, %s, ARRAY[%s])', :bk8, :p2, :b1),
  'the booking has 2 tickets, but 1 new seats were given');
SELECT t_breaks('BR7', 'move the HELD booking B-990109',
  format('CALL move_booking(%s, %s, ARRAY[%s])', :bk9, :p2, :b1),
  'only a CONFIRMED booking can be moved');
SELECT t_valid('BR7', 'move B-990108 to P-990102, PAR B-1, B-2',
  format('CALL move_booking(%s, %s, ARRAY[%s, %s])', :bk8, :p2, :b1, :b2));
SELECT t_state('BR7', 'B-990108: new seats SOLD, old seats AVAILABLE, prices (700.00) and total (1704.00) unchanged',
  format($q$(SELECT performance_id FROM booking WHERE booking_id = %1$s) = %2$s
         AND (SELECT count(*) FROM performance_seat WHERE performance_id = %2$s AND seat_id IN (%4$s, %5$s)
                AND status = 'SOLD' AND held_by_booking_id = %1$s) = 2
         AND (SELECT count(*) FROM performance_seat WHERE performance_id = %3$s AND seat_id IN (%6$s, %7$s)
                AND status = 'AVAILABLE') = 2
         AND (SELECT array_agg(unit_price::numeric ORDER BY line_no) FROM booking_line WHERE booking_id = %1$s) = ARRAY[700.00, 700.00]
         AND (SELECT total_amount FROM booking WHERE booking_id = %1$s) = 1704.00$q$,
         :bk8, :p2, :p1, :b1, :b2, :a5, :a6));

-- ===========================================================================
-- BR8  refunds in parts, never more than paid (only cancelled bookings)
-- ===========================================================================
SELECT t_breaks('BR8', 'refund the CHECKED_IN booking B-990101',
  format($q$INSERT INTO refund (booking_id, amount, reason) VALUES (%s, 100.00, 'test')$q$, :bk1),
  'only CANCELLED bookings are refunded');
SELECT t_valid('BR8', 'cancel B-990108 (CONFIRMED); its seats are released',
  format($q$UPDATE booking SET status = 'CANCELLED', closed_at = now() WHERE booking_id = %s$q$, :bk8));
SELECT t_valid('BR8', 'refund B-990108 in two parts: 1000.00 + 704.00 = 1704.00 paid',
  format($q$INSERT INTO refund (booking_id, amount, reason) VALUES (%1$s, 1000.00, 'test part 1');
            INSERT INTO refund (booking_id, amount, reason) VALUES (%1$s, 704.00, 'test part 2')$q$, :bk8));
SELECT t_breaks('BR8', 'refund 0.01 more for B-990108',
  format($q$INSERT INTO refund (booking_id, amount, reason) VALUES (%s, 0.01, 'test part 3')$q$, :bk8),
  'more than the 1704.00 TRY paid');
SELECT t_state('BR8', 'B-990108: refunded = paid, seats PAR B-1, B-2 of P-990102 AVAILABLE',
  format($q$(SELECT sum(amount) FROM refund WHERE booking_id = %1$s) = (SELECT sum(amount) FROM payment WHERE booking_id = %1$s)
         AND (SELECT count(*) FROM performance_seat WHERE performance_id = %2$s AND seat_id IN (%3$s, %4$s)
                AND status = 'AVAILABLE') = 2$q$, :bk8, :p2, :b1, :b2));

-- ===========================================================================
-- BR9  total = (lines - discount + 10.00 per ticket) * 1.20; payments never
--      more than the total
-- ===========================================================================
SELECT t_state('BR9', 'B-990101: 2 x 600.00 -> (1200.00 + 20.00) * 1.20 = 1464.00 = booking_total()',
  format($q$(SELECT total_amount FROM booking WHERE booking_id = %1$s) = 1464.00
         AND booking_total(%1$s) = 1464.00$q$, :bk1));
SELECT t_valid('BR9', 'B-990104 holds PAR A-8 (total 852.00) and pays in two parts, 500.00 + 352.00',
  format($q$CALL hold_seats(%1$s, ARRAY[%2$s]);
            INSERT INTO payment (booking_id, amount, method, reference) VALUES (%1$s, 500.00, 'CARD', 'T-990104a');
            INSERT INTO payment (booking_id, amount, method, reference) VALUES (%1$s, 352.00, 'GIFT_VOUCHER', 'T-990104b')$q$,
         :bk4, :a8));
SELECT t_breaks('BR9', 'pay 0.01 more for B-990104',
  format($q$INSERT INTO payment (booking_id, amount, method, reference) VALUES (%s, 0.01, 'CARD', 'T-990104c')$q$, :bk4),
  'more than the total of 852.00 TRY');
SELECT t_breaks('BR9', 'redeem TEST991 for the paid booking B-990104 (total would drop below the paid amount)',
  format('INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (%s, %s)', :bk4, :promo2),
  'would be less than the 852.00 TRY already paid');
SELECT t_breaks('BR9', 'set the total of B-990104 by hand',
  format('UPDATE booking SET total_amount = 1.00 WHERE booking_id = %s', :bk4),
  'derived data');

-- ===========================================================================
-- BR10 used master data cannot be deleted; a performance without bookings
--      is deleted with its price list, seat statuses and history
-- ===========================================================================
SELECT t_breaks('BR10', 'delete venue ESK-01 (it has halls)',
  $q$DELETE FROM venue WHERE venue_code = 'ESK-01'$q$, 'violates foreign key constraint');
SELECT t_breaks('BR10', 'delete hall ESK01-H2 (it has performances)',
  $q$DELETE FROM hall WHERE hall_code = 'ESK01-H2'$q$, 'violates foreign key constraint');
SELECT t_breaks('BR10', 'delete seat PAR A-1 (it has statuses and bookings)',
  format('DELETE FROM seat WHERE seat_id = %s', :a1), 'violates foreign key constraint');
SELECT t_breaks('BR10', 'delete event E-029 (it has performances)',
  $q$DELETE FROM event WHERE event_code = 'E-029'$q$, 'violates foreign key constraint');
SELECT t_breaks('BR10', 'delete the customer of the test bookings',
  format('DELETE FROM customer WHERE customer_id = %s', :cust), 'violates foreign key constraint');
SELECT t_breaks('BR10', 'delete promo code TEST990 (it was redeemed)',
  format('DELETE FROM promo_code WHERE promo_code_id = %s', :promo1), 'violates foreign key constraint');
SELECT t_breaks('BR10', 'delete performance P-990101 (it has bookings)',
  format('DELETE FROM performance WHERE performance_id = %s', :p1), 'violates foreign key constraint');
SELECT t_valid('BR10', 'delete performance P-990103 (no bookings)',
  format('DELETE FROM performance WHERE performance_id = %s', :p3));
SELECT t_state('BR10', 'no price list, seat status or history row of P-990103 is left',
  format($q$NOT EXISTS (SELECT 1 FROM price_list WHERE performance_id = %1$s)
         AND NOT EXISTS (SELECT 1 FROM performance_seat WHERE performance_id = %1$s)
         AND NOT EXISTS (SELECT 1 FROM seat_status_history WHERE performance_id = %1$s)$q$, :p3));

-- ===========================================================================
-- BR11 price and contract-term changes in the audit log (old, new, user, time)
-- ===========================================================================
SELECT t_state('BR11', 'the CAT1 price change of P-990101 is logged: 600.00 -> 700.00, by this user, now',
  format($q$EXISTS (SELECT 1 FROM audit_log
                    WHERE table_name = 'price_list' AND operation = 'UPDATE'
                      AND row_key = jsonb_build_object('performance_id', %s, 'category_code', 'CAT1')
                      AND (old_data ->> 'price')::numeric = 600.00 AND (new_data ->> 'price')::numeric = 700.00
                      AND changed_by = current_user AND changed_at = now())$q$, :p1));
SELECT t_valid('BR11', 'ticket_admin raises the contract fee of the organizer of E-029 by 1000.00',
  $q$UPDATE organizer SET contract_fee = contract_fee + 1000
     WHERE organizer_id = (SELECT organizer_id FROM event WHERE event_code = 'E-029')$q$,
  'ticket_admin');
SELECT t_state('BR11', 'the contract change is logged with old and new fee, changed_by = ticket_admin',
  $q$EXISTS (SELECT 1 FROM audit_log a
             WHERE a.table_name = 'organizer'
               AND (a.new_data ->> 'contract_fee')::numeric = (a.old_data ->> 'contract_fee')::numeric + 1000
               AND a.changed_by = 'ticket_admin')$q$);
SELECT count(*) AS audit_rows_before FROM audit_log \gset
SELECT t_valid('BR11', 'change only the phone of an organizer (not a contract term)',
  $q$UPDATE organizer SET phone = phone || '' WHERE organizer_id = (SELECT organizer_id FROM event WHERE event_code = 'E-029')$q$);
SELECT t_state('BR11', 'the phone change is not logged',
  format('(SELECT count(*) FROM audit_log) = %s', :audit_rows_before));
SELECT t_breaks('BR11', 'write an audit row by hand',
  $q$INSERT INTO audit_log (table_name, operation, row_key, new_data) VALUES ('organizer', 'INSERT', '{}', '{}')$q$,
  'written only by the audit trigger');
SELECT t_breaks('BR11', 'delete the audit log',
  'DELETE FROM audit_log', 'audit_log is insert-only');

-- ===========================================================================
-- BR12 only finance officers and administrators read the contract terms
-- (all roles: sql/21_security_tests.sql)
-- ===========================================================================
SELECT t_breaks('BR12', 'event_planner reads commission_rate',
  'SELECT commission_rate FROM organizer', 'permission denied for table organizer', 'event_planner');
SELECT t_breaks('BR12', 'auditor reads contract_fee',
  'SELECT contract_fee FROM organizer', 'permission denied for table organizer', 'auditor');
SELECT t_valid('BR12', 'finance_officer reads commission_rate and contract_fee',
  'SELECT commission_rate, contract_fee FROM organizer', 'finance_officer');
SELECT t_valid('BR12', 'event_planner reads organizers through v_organizer_directory',
  'SELECT name, email FROM v_organizer_directory', 'event_planner');

-- ---------------------------------------------------------------------------
-- Summary: every rule must have at least one breaking test and one valid
-- operation or state test, all PASS (a FAIL has already stopped the script).
-- ---------------------------------------------------------------------------
\o
\echo '== Tests of BR1-BR12'
SELECT n, br, kind, test, outcome FROM t_result ORDER BY n;

\echo '-- the message each breaking test was rejected with'
SELECT n, br, detail AS rejected_with FROM t_result WHERE kind = 'breaks' ORDER BY n;

SELECT br,
       count(*) FILTER (WHERE kind = 'breaks') AS breaking_tests,
       count(*) FILTER (WHERE kind <> 'breaks') AS valid_and_state_tests,
       count(*) FILTER (WHERE outcome = 'PASS') AS passed
FROM t_result
GROUP BY br
ORDER BY substr(br, 3)::int;

SELECT count(DISTINCT br) FILTER (WHERE kind = 'breaks') = 12
   AND count(DISTINCT br) FILTER (WHERE kind <> 'breaks') = 12
   AND bool_and(outcome = 'PASS') AS ok,
       count(*) AS tests
FROM t_result \gset
\if :ok
\echo 'ALL' :tests 'TESTS PASS (BR1-BR12, every rule broken at least once and used validly)'
\else
DO $$ BEGIN RAISE EXCEPTION '20_tests: a rule has no breaking or no valid test'; END $$;
\endif

ROLLBACK;
