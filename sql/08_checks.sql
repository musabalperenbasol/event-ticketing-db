-- 08_checks.sql
-- Consistency checks of the stored data, run at the end of every build.
--
-- Part 1 counts the rows that break a rule; every count must be 0.
-- Part 2 compares the size of the sample data with the minimum the project
-- asks for. The build stops with an error if any check fails, so a change of
-- the generator or of a trigger cannot leave broken data behind unnoticed.
--
-- Part 1 raises its error before Part 2 runs, and the error names every
-- broken rule, so a broken rule is never reported as "sample data too small".
-- Run with -v fixture=1 to skip Part 2 on a small test fixture (see
-- tests/run_seat_history_fixture.sh).

SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- Part 1: rules (number of rows that break the rule; must be 0)
-- ---------------------------------------------------------------------------
-- bad_keys names the broken rows (business keys) where a check fills it in,
-- so a failure says WHICH performance and seat it is about, not only how many.
CREATE TEMP TABLE consistency_check (check_no integer PRIMARY KEY, rule text, bad_rows bigint, bad_keys text);

-- Sums per booking and the latest history row per seat, computed once (the
-- checks must stay fast without the indexes of 07_indexes.sql).
CREATE TEMP TABLE booking_money AS
SELECT b.booking_id, b.status, b.total_amount,
       (SELECT sum(amount) FROM payment p WHERE p.booking_id = b.booking_id) AS paid,
       (SELECT sum(amount) FROM refund r  WHERE r.booking_id = b.booking_id) AS refunded
FROM booking b;

CREATE TEMP TABLE last_history AS
SELECT DISTINCT ON (performance_id, seat_id) performance_id, seat_id, new_status, booking_id, changed_at
FROM seat_status_history
ORDER BY performance_id, seat_id, changed_at DESC, history_id DESC;

-- Rows that break check 6, with the keys of the performance and the seat.
CREATE TEMP TABLE bad_seat_status AS
SELECT p.performance_code, sc.section_code, s.row_label, s.seat_number,
       ps.performance_id, ps.seat_id
FROM performance_seat ps
JOIN performance p ON p.performance_id = ps.performance_id
JOIN seat s        ON s.seat_id = ps.seat_id
JOIN section sc    ON sc.section_id = s.section_id
LEFT JOIN last_history last ON last.performance_id = ps.performance_id AND last.seat_id = ps.seat_id
WHERE last.new_status IS DISTINCT FROM ps.status
   OR last.changed_at <> ps.status_since
   OR (ps.status IN ('HELD', 'SOLD') AND last.booking_id IS DISTINCT FROM ps.held_by_booking_id);

INSERT INTO consistency_check VALUES

-- Money (BR8, BR9)
( 1, 'BR9  stored booking total = booking_total() of its lines and promo code',
  (SELECT count(*) FROM booking b WHERE b.total_amount <> booking_total(b.booking_id))),

( 2, 'BR9  payments of a booking <= its total',
  (SELECT count(*) FROM booking_money WHERE paid > total_amount)),

( 3, 'data confirmed and checked-in bookings are paid in full',
  (SELECT count(*) FROM booking_money
   WHERE status IN ('CONFIRMED', 'CHECKED_IN') AND paid IS DISTINCT FROM total_amount)),

( 4, 'BR8  refunds of a booking <= its payments',
  (SELECT count(*) FROM booking_money WHERE refunded > coalesce(paid, 0))),

( 5, 'BR4  line price = price-list price of the seat''s category (no price changes yet)',
  (SELECT count(*) FROM booking_line bl
   JOIN booking b    ON b.booking_id = bl.booking_id
   JOIN seat s       ON s.seat_id = bl.seat_id
   JOIN section sc   ON sc.section_id = s.section_id
   JOIN price_list pl ON pl.performance_id = b.performance_id AND pl.category_code = sc.category_code
   WHERE bl.unit_price <> pl.price)),

-- Seats (BR1, BR6)
( 6, 'BR6  current seat status = latest history row (status, holder, time)',
  (SELECT count(*) FROM bad_seat_status)),

( 7, 'BR6  history of a seat chains: old_status = new_status of the row before',
  (SELECT count(*) FROM (
     SELECT h.old_status,
            lag(h.new_status) OVER (PARTITION BY h.performance_id, h.seat_id ORDER BY h.changed_at, h.history_id) AS prev
     FROM seat_status_history h) x
   WHERE x.old_status IS DISTINCT FROM x.prev)),

( 8, 'BR1  seats_remaining = number of AVAILABLE seats',
  (SELECT count(*) FROM performance p
   LEFT JOIN (SELECT performance_id, count(*) AS n FROM performance_seat
              WHERE status = 'AVAILABLE' GROUP BY performance_id) a USING (performance_id)
   WHERE p.seats_remaining <> coalesce(a.n, 0))),

( 9, 'BR1  every seat of the hall has a status for each performance',
  (SELECT count(*) FROM performance p
   JOIN section sc ON sc.hall_id = p.hall_id
   JOIN seat s ON s.section_id = sc.section_id
   LEFT JOIN performance_seat ps ON ps.performance_id = p.performance_id AND ps.seat_id = s.seat_id
   WHERE ps.seat_id IS NULL)),

(10, 'BR2  a HELD seat belongs to a HELD booking, a SOLD seat to a CONFIRMED/CHECKED_IN one',
  (SELECT count(*) FROM performance_seat ps
   JOIN booking b ON b.booking_id = ps.held_by_booking_id
   WHERE (ps.status = 'HELD' AND b.status <> 'HELD')
      OR (ps.status = 'SOLD' AND b.status NOT IN ('CONFIRMED', 'CHECKED_IN')))),

(11, 'BR2  every line of a live booking holds its seat (HELD or SOLD by that booking)',
  (SELECT count(*) FROM booking_line bl
   JOIN booking b ON b.booking_id = bl.booking_id
   LEFT JOIN performance_seat ps ON ps.performance_id = b.performance_id AND ps.seat_id = bl.seat_id
   WHERE b.status IN ('HELD', 'CONFIRMED', 'CHECKED_IN')
     AND (ps.held_by_booking_id IS DISTINCT FROM b.booking_id
          OR ps.status <> CASE WHEN b.status = 'HELD' THEN 'HELD' ELSE 'SOLD' END::seat_status))),

(12, 'BR1  a seat is in at most one live booking of a performance',
  (SELECT count(*) FROM (
     SELECT b.performance_id, bl.seat_id
     FROM booking_line bl JOIN booking b ON b.booking_id = bl.booking_id
     WHERE b.status IN ('HELD', 'CONFIRMED', 'CHECKED_IN')
     GROUP BY 1, 2 HAVING count(*) > 1) x)),

-- Promo codes (BR5)
(13, 'BR5  redemptions of a code <= max_redemptions',
  (SELECT count(*) FROM promo_code pc
   JOIN (SELECT promo_code_id, count(*) AS n FROM promo_redemption GROUP BY promo_code_id) r USING (promo_code_id)
   WHERE r.n > pc.max_redemptions)),

(14, 'BR5  redeemed inside the validity period, with the code''s discount',
  (SELECT count(*) FROM promo_redemption r
   JOIN promo_code pc ON pc.promo_code_id = r.promo_code_id
   WHERE r.redeemed_at < pc.valid_from OR r.redeemed_at >= pc.valid_to
      OR r.discount_pct <> pc.discount_pct)),

-- Check-in (BR3)
(15, 'BR3  check-ins only for CHECKED_IN bookings, and each of them has one',
  (SELECT count(*) FROM booking b
   LEFT JOIN (SELECT DISTINCT booking_id FROM check_in) ci USING (booking_id)
   WHERE (b.status = 'CHECKED_IN') <> (ci.booking_id IS NOT NULL))),

(16, 'data door staff checks in at the venue of the performance',
  (SELECT count(*) FROM check_in ci
   JOIN booking b ON b.booking_id = ci.booking_id
   JOIN performance p ON p.performance_id = b.performance_id
   JOIN hall h ON h.hall_id = p.hall_id
   JOIN staff st ON st.staff_id = ci.door_staff_id
   WHERE st.job <> 'DOOR_STAFF' OR st.venue_id <> h.venue_id)),

-- Nothing happens before its cause
(17, 'time booking held after the customer registered, after sales opened, before the start',
  (SELECT count(*) FROM booking b
   JOIN customer c ON c.customer_id = b.customer_id
   JOIN performance p ON p.performance_id = b.performance_id
   JOIN (SELECT performance_id, min(changed_at) AS opened FROM seat_status_history
         GROUP BY performance_id) so ON so.performance_id = p.performance_id
   WHERE b.hold_started_at < c.registered_at
      OR b.hold_started_at >= p.starts_at
      OR b.hold_started_at < so.opened)),

(18, 'time confirmed before the start, closed after the hold',
  (SELECT count(*) FROM booking b
   JOIN performance p ON p.performance_id = b.performance_id
   WHERE b.confirmed_at >= p.starts_at
      OR b.closed_at < coalesce(b.confirmed_at, b.hold_started_at))),

(19, 'time payment after the hold and redemption, not after the confirmation',
  (SELECT count(*) FROM payment pa
   JOIN booking b ON b.booking_id = pa.booking_id
   LEFT JOIN promo_redemption r ON r.booking_id = b.booking_id
   WHERE pa.paid_at < b.hold_started_at
      OR pa.paid_at < r.redeemed_at
      OR pa.paid_at > b.confirmed_at)),

(20, 'time refund after the cancellation and after the payments',
  (SELECT count(*) FROM refund rf
   JOIN booking b ON b.booking_id = rf.booking_id
   LEFT JOIN (SELECT booking_id, max(paid_at) AS last_paid FROM payment GROUP BY booking_id) pa
          ON pa.booking_id = b.booking_id
   WHERE b.status <> 'CANCELLED'
      OR rf.refunded_at < b.closed_at
      OR rf.refunded_at < pa.last_paid)),

(21, 'time check-in after the confirmation',
  (SELECT count(*) FROM check_in ci
   JOIN booking b ON b.booking_id = ci.booking_id
   WHERE ci.checked_in_at < b.confirmed_at)),

(22, 'time seat history of a booking not before its hold started',
  (SELECT count(*) FROM seat_status_history h
   JOIN booking b ON b.booking_id = h.booking_id
   WHERE h.changed_at < b.hold_started_at));

-- Keys of the broken rows (first 10, in key order).
UPDATE consistency_check SET bad_keys = (
  SELECT string_agg(k, ', ' ORDER BY performance_code, section_code, row_label, seat_number)
  FROM (SELECT format('%s %s %s-%s', performance_code, section_code, row_label, seat_number) AS k,
               performance_code, section_code, row_label, seat_number
        FROM bad_seat_status
        ORDER BY performance_code, section_code, row_label, seat_number
        LIMIT 10) x)
WHERE check_no = 6 AND bad_rows > 0;

SELECT check_no AS "#", rule, bad_rows AS "bad rows",
       CASE WHEN bad_rows = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM consistency_check
ORDER BY check_no;

-- Broken rows by key (printed only when check 6 fails).
SELECT EXISTS (SELECT FROM bad_seat_status) AS seat_status_broken \gset
\if :seat_status_broken
\echo 'check 6 failed for these seats (performance, section, row, seat):'
SELECT performance_code, section_code, row_label, seat_number, performance_id, seat_id
FROM bad_seat_status
ORDER BY performance_code, section_code, row_label, seat_number;
\endif

DO $$
DECLARE
  failed text;
BEGIN
  SELECT string_agg(format('check %s "%s" (%s rows%s)', check_no, rule, bad_rows,
                           CASE WHEN bad_keys IS NOT NULL THEN ': ' || bad_keys ELSE '' END),
                    '; ' ORDER BY check_no)
  INTO failed
  FROM consistency_check WHERE bad_rows <> 0;
  IF failed IS NOT NULL THEN
    RAISE EXCEPTION 'consistency checks failed: %', failed
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;
END;
$$;

\if :{?fixture}
\echo 'fixture run: sample data size (Part 2) not checked'
DROP TABLE consistency_check, booking_money, last_history, bad_seat_status;
\quit
\endif

-- ---------------------------------------------------------------------------
-- Part 2: size of the sample data
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE volume_check (what text PRIMARY KEY, actual bigint, minimum bigint);

INSERT INTO volume_check VALUES
  ('venues',                          (SELECT count(*) FROM venue),               5),
  ('seats',                           (SELECT count(*) FROM seat),             2500),
  ('performances',                    (SELECT count(*) FROM performance),       100),
  ('customers',                       (SELECT count(*) FROM customer),          300),
  ('bookings',                        (SELECT count(*) FROM booking),           400),
  ('booking lines',                   (SELECT count(*) FROM booking_line),     1200),
  ('payments',                        (SELECT count(*) FROM payment),           350),
  ('refunds',                         (SELECT count(*) FROM refund),             30),
  ('promo codes',                     (SELECT count(*) FROM promo_code),         10),
  ('promo redemptions',               (SELECT count(*) FROM promo_redemption),   80),
  ('check-ins',                       (SELECT count(*) FROM check_in),          600),
  ('usher assignments',               (SELECT count(*) FROM usher_assignment),  150),
  ('performances >= 90 % sold',
   (SELECT count(*) FROM (
      SELECT performance_id FROM performance_seat
      GROUP BY performance_id
      HAVING count(*) FILTER (WHERE status = 'SOLD') >= 0.9 * count(*)) x),         3);

SELECT what, actual, minimum, CASE WHEN actual >= minimum THEN 'PASS' ELSE 'FAIL' END AS result
FROM volume_check
ORDER BY what;

DO $$
DECLARE
  failed text;
BEGIN
  SELECT string_agg(format('%s (%s < %s)', what, actual, minimum), ', ' ORDER BY what) INTO failed
  FROM volume_check WHERE actual < minimum;
  IF failed IS NOT NULL THEN
    RAISE EXCEPTION 'sample data too small: %', failed;
  END IF;
END;
$$;

DROP TABLE consistency_check, volume_check, booking_money, last_history, bad_seat_status;
