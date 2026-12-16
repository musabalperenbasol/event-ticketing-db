-- generate_perf_data.sql
-- Performance data for the index experiments (sql/07_indexes.sql): the
-- archived 2025 season, which adds more than 300,000 historic rows to the
-- large table ticket.seat_status_history.
--
-- NOT part of build.sh (the build must stay fast). Run it after a build:
--     ./build.sh
--     psql -d ticketing -f perf/generate_perf_data.sql        (about 1 minute)
--     psql -d ticketing -v explain=1 -f sql/07_indexes.sql    (before/after EXPLAIN)
-- Running it a second time is refused (the 2025 season exists already);
-- run ./build.sh to start again.
--
-- What it adds (all deterministic: the "random" choices come from hashtext()
-- of the codes, so every run gives the same rows):
--   * 600 performances P-250001 .. P-250600 in 2025: every hall plays once a
--     week (50 weeks), always an event it also plays in 2026;
--   * their price lists (the 2026 prices of the hall's categories, 15 % lower);
--   * their seat maps: one creation row per seat, 90 days before the start;
--   * about 31,000 bookings B-200001 .. with 2-4 seats next to each other,
--     held 1-60 days before the start; 88 % paid and confirmed (seats SOLD),
--     12 % never paid and expired after the 10-minute hold (seats released).
--     25 % are sold at the box office by the venue's clerk.
--
-- Every row goes through the same triggers as the seed: a hold is a history
-- row (trigger 1), the line price comes from the price list (trigger 3),
-- payments are checked (trigger 5), and confirming or expiring a booking is a
-- status update (trigger 2) that writes the SOLD / AVAILABLE history rows.
-- So the extra rows are consistent, and sql/08_checks.sql still passes on them.
-- The performances are in the past and lie before the 2026 data, so the 2026
-- queries of sql/10_queries.sql keep their row counts except where a query
-- does not filter by year.

SET search_path = ticket;
\set ON_ERROR_STOP 1
\timing on

BEGIN;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM performance WHERE performance_code = 'P-250001') THEN
    RAISE EXCEPTION 'the 2025 performance data exists already; run ./build.sh to start again';
  END IF;
END;
$$;

SELECT count(*) AS history_rows_before FROM seat_status_history \gset

-- h(text): a fixed pseudo-random number >= 0 for a text (no overflow of abs()).
CREATE FUNCTION pg_temp.h(t text) RETURNS integer
LANGUAGE sql IMMUTABLE AS 'SELECT (abs(hashtext(t)::bigint) % 2147483647)::integer';

-- ---------------------------------------------------------------------------
-- 1. Performances: hall h (1..12, by hall_code) plays in week k (0..49) of 2025
--    on weekday (h mod 7), at 19:00, 20:00 or 21:00. The event is one the hall
--    also plays in 2026, taken in turn.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE perf_hall AS
SELECT h.hall_id, h.venue_id, row_number() OVER (ORDER BY h.hall_code)::integer AS h_no,
       array_agg(DISTINCT p.event_id ORDER BY p.event_id) AS events
FROM hall h
JOIN performance p ON p.hall_id = h.hall_id
GROUP BY h.hall_id, h.venue_id, h.hall_code;

INSERT INTO performance (performance_code, event_id, hall_id, starts_at, ends_at)
SELECT 'P-25' || lpad(((ph.h_no - 1) * 50 + k + 1)::text, 4, '0'),
       e.event_id, ph.hall_id, st.starts_at, st.starts_at + make_interval(mins => e.duration_min)
FROM perf_hall ph
CROSS JOIN generate_series(0, 49) k
CROSS JOIN LATERAL (SELECT ph.events[1 + k % cardinality(ph.events)] AS event_id) pick
JOIN event e ON e.event_id = pick.event_id
CROSS JOIN LATERAL (
  SELECT timestamptz '2025-01-06 19:00:00+03'
         + make_interval(days => k * 7 + ph.h_no % 7, hours => ph.h_no % 3) AS starts_at) st
ORDER BY 1;

CREATE TEMP TABLE perf_p AS
SELECT p.performance_id, p.performance_code, p.hall_id, ph.venue_id, p.starts_at,
       -- share of seats that is booked: 35 % .. 89 %
       0.35 + (pg_temp.h((p.performance_code)) % 55) / 100.0 AS booked_share,
       -- seats per booking: 2, 3 or 4
       2 + pg_temp.h((p.performance_code || '/size')) % 3 AS group_size
FROM performance p
JOIN perf_hall ph ON ph.hall_id = p.hall_id
WHERE p.performance_code LIKE 'P-25____';

-- ---------------------------------------------------------------------------
-- 2. Price lists: each category of the hall, at 85 % of its lowest 2026 price
--    in that hall, rounded to 10 TRY.
-- ---------------------------------------------------------------------------
INSERT INTO price_list (performance_id, category_code, price)
SELECT pp.performance_id, pl.category_code, round(min(pl.price) * 0.85, -1)
FROM perf_p pp
JOIN performance p26 ON p26.hall_id = pp.hall_id AND p26.performance_code NOT LIKE 'P-25____'
JOIN price_list pl ON pl.performance_id = p26.performance_id
GROUP BY pp.performance_id, pl.category_code
ORDER BY 1, 2;

-- ---------------------------------------------------------------------------
-- 3. Seat maps: sales open 90 days before the start (trigger 1 creates the
--    current status of every seat).
-- ---------------------------------------------------------------------------
INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, changed_by, reason)
SELECT pp.performance_id, s.seat_id, 'AVAILABLE', pp.starts_at - interval '90 days', 'perf', 'sales opened'
FROM perf_p pp
JOIN section sc ON sc.hall_id = pp.hall_id
JOIN seat s ON s.section_id = sc.section_id
ORDER BY pp.performance_id, s.seat_id;

-- ---------------------------------------------------------------------------
-- 4. Bookings: the booked seats of a performance, in seating order (section,
--    row, number), are cut into groups of group_size neighbouring seats; one
--    group = one booking.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE perf_line AS
SELECT x.performance_id, x.performance_code, x.seat_id,
       (x.rn - 1) / x.group_size AS group_no,
       ((x.rn - 1) % x.group_size + 1)::smallint AS line_no
FROM (
  SELECT pp.performance_id, pp.performance_code, pp.group_size, s.seat_id,
         row_number() OVER (PARTITION BY pp.performance_id
                            ORDER BY sc.section_code, length(s.row_label), s.row_label, s.seat_number) AS rn
  FROM perf_p pp
  JOIN section sc ON sc.hall_id = pp.hall_id
  JOIN seat s ON s.section_id = sc.section_id
  WHERE pg_temp.h((pp.performance_code || '/' || s.seat_id)) % 1000 < pp.booked_share * 1000
) x;

CREATE TEMP TABLE perf_booking AS
SELECT g.*,
       'B-' || (200000 + row_number() OVER (ORDER BY g.hold_at, g.performance_id, g.group_no)) AS booking_code
FROM (
  SELECT pp.performance_id, pp.venue_id, l.group_no,
         pg_temp.h((pp.performance_code || '#' || l.group_no)) AS h,
         -- held 1-60 days before the start, at a time between 09:00 and 22:59
         date_trunc('day', pp.starts_at - make_interval(days => 1 + pg_temp.h((pp.performance_code || '#' || l.group_no)) % 60))
           + make_interval(hours => 9 + pg_temp.h((pp.performance_code || '@' || l.group_no)) % 14,
                           secs  => pg_temp.h((pp.performance_code || '!' || l.group_no)) % 3600) AS hold_at
  FROM perf_p pp
  JOIN (SELECT DISTINCT performance_id, group_no FROM perf_line) l ON l.performance_id = pp.performance_id
) g;

ALTER TABLE perf_booking ADD COLUMN customer_id integer, ADD COLUMN clerk_id integer,
                         ADD COLUMN expires boolean, ADD COLUMN booking_id integer;

-- 12 % are never paid and expire; 25 % are sold at the box office; the
-- customer is one who had registered before the hold.
UPDATE perf_booking pb
SET expires = (pb.h % 100 < 12),
    clerk_id = CASE WHEN pb.h % 4 = 0 THEN
                 (SELECT st.staff_id FROM staff st
                  WHERE st.venue_id = pb.venue_id AND st.job = 'BOX_OFFICE_CLERK'
                  ORDER BY st.staff_id LIMIT 1) END,
    customer_id = (SELECT c.customer_id FROM customer c
                   WHERE c.registered_at < pb.hold_at
                   ORDER BY c.customer_id
                   OFFSET pb.h % (SELECT count(*) FROM customer c2 WHERE c2.registered_at < pb.hold_at)
                   LIMIT 1);

INSERT INTO booking (booking_code, customer_id, performance_id, channel, clerk_id, hold_started_at)
SELECT booking_code, customer_id, performance_id,
       CASE WHEN clerk_id IS NULL THEN 'ONLINE' ELSE 'BOX_OFFICE' END, clerk_id, hold_at
FROM perf_booking
ORDER BY hold_at, booking_code;

UPDATE perf_booking pb SET booking_id = b.booking_id
FROM booking b WHERE b.booking_code = pb.booking_code;

-- the seats are held (trigger 1) ...
INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, changed_at, changed_by, reason)
SELECT pl.performance_id, pl.seat_id, 'HELD', pb.booking_id, pb.hold_at, 'perf', 'seat held'
FROM perf_line pl
JOIN perf_booking pb ON pb.performance_id = pl.performance_id AND pb.group_no = pl.group_no
ORDER BY pb.hold_at, pl.seat_id;

-- ... and become the booking's lines, priced from the price list (trigger 3)
INSERT INTO booking_line (booking_id, line_no, seat_id)
SELECT pb.booking_id, pl.line_no, pl.seat_id
FROM perf_line pl
JOIN perf_booking pb ON pb.performance_id = pl.performance_id AND pb.group_no = pl.group_no
ORDER BY pb.booking_id, pl.line_no;

-- 5. Paid in full 2-6 minutes after the hold (cash only at the box office) ...
INSERT INTO payment (booking_id, amount, method, reference, paid_at, clerk_id)
SELECT b.booking_id, b.total_amount,
       CASE WHEN pb.clerk_id IS NOT NULL AND pb.h % 3 = 0 THEN 'CASH' ELSE 'CARD' END,
       CASE WHEN pb.clerk_id IS NOT NULL AND pb.h % 3 = 0 THEN NULL
            ELSE 'AUTH-' || lpad((pb.h % 1000000)::text, 6, '0') END,
       pb.hold_at + make_interval(secs => 120 + pb.h % 240), pb.clerk_id
FROM perf_booking pb
JOIN booking b ON b.booking_id = pb.booking_id
WHERE NOT pb.expires
ORDER BY pb.hold_at;

-- 6. ... and confirmed a minute later (trigger 2 sells the seats) ...
UPDATE booking b
SET status = 'CONFIRMED', confirmed_at = pb.hold_at + make_interval(secs => 180 + pb.h % 240)
FROM perf_booking pb
WHERE pb.booking_id = b.booking_id AND NOT pb.expires;

-- 7. ... or never paid: expired 10-30 minutes after the hold (seats released).
UPDATE booking b
SET status = 'EXPIRED', closed_at = pb.hold_at + make_interval(mins => 10 + pb.h % 21)
FROM perf_booking pb
WHERE pb.booking_id = b.booking_id AND pb.expires;

SELECT (SELECT count(*) FROM perf_p)                         AS performances_2025,
       (SELECT count(*) FROM perf_booking)                   AS bookings_2025,
       (SELECT count(*) FROM perf_line)                      AS booking_lines_2025,
       (SELECT count(*) FROM seat_status_history) - :history_rows_before AS extra_history_rows,
       (SELECT count(*) FROM seat_status_history)            AS history_rows_now;

DO $$
BEGIN
  IF (SELECT count(*) FROM seat_status_history h
      JOIN performance p USING (performance_id)
      WHERE p.performance_code LIKE 'P-25____') < 300000 THEN
    RAISE EXCEPTION 'fewer than 300,000 extra seat_status_history rows were generated';
  END IF;
END;
$$;

COMMIT;

-- Fresh statistics for the planner (sql/07_indexes.sql runs ANALYZE again).
ANALYZE;
