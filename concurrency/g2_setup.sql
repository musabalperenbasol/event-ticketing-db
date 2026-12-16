-- g2_setup.sql
-- Data for the four concurrency experiments (Part G2). The experiments
-- commit their changes, and some of them switch the triggers off to show
-- what goes wrong without them, so they run in their OWN database built for
-- them, never in the main database "ticketing":
--     concurrency/run_experiment.sh 1      (builds ticketing_lab, runs this
--                                           file, then both sessions)
--
-- Everything is created relative to now() (holds last 10 minutes):
--   performance P-990901 of E-029 in hall ESK01-H2, starting in 30 days,
--     price list and seat map open (all seats AVAILABLE)
--   bookings B-990911 .. B-990930, all HELD, customer = first customer,
--     for P-990901
--   promo codes for G2.4, each valid now and with max_redemptions = 2, of
--     which 1 is already used (by B-990921 .. B-990924), so ONE use is left:
--       LASTRC (part 1, READ COMMITTED), LASTRR (part 2, REPEATABLE READ),
--       LASTSER (part 3, SERIALIZABLE), LASTFIX (part 4, trigger 7)
--
-- Who uses what:
--   G2.1 / G2.2  performance.seats_remaining of P-990901;
--                part 4 of G2.1: B-990911 holds PAR A-5, B-990912 PAR A-6
--   G2.3         part 1: B-990913 (session A), B-990914 (session B) on PAR A-1, A-2
--                part 2: B-990915 (session A), B-990916 (session B) on PAR A-3, A-4
--   G2.4         part 1: B-990925 / B-990926, part 2: B-990927 / B-990928,
--                part 3: B-990929 / B-990930, part 4: B-990917 / B-990918

SET search_path = ticket;
\set ON_ERROR_STOP 1

BEGIN;

INSERT INTO performance (performance_code, event_id, hall_id, starts_at, ends_at)
SELECT 'P-990901', e.event_id, h.hall_id,
       date_trunc('hour', now()) + interval '30 days 20 hours',
       date_trunc('hour', now()) + interval '30 days 20 hours' + make_interval(mins => e.duration_min)
FROM event e, hall h
WHERE e.event_code = 'E-029' AND h.hall_code = 'ESK01-H2';

INSERT INTO price_list (performance_id, category_code, price)
SELECT p.performance_id, c.category_code, c.price
FROM performance p,
     (VALUES ('VIP', 900.00), ('CAT1', 600.00), ('CAT2', 400.00)) c(category_code, price)
WHERE p.performance_code = 'P-990901';

INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, reason)
SELECT p.performance_id, s.seat_id, 'AVAILABLE', now() - interval '1 day', 'sales opened'
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id
JOIN seat s ON s.section_id = sc.section_id
WHERE p.performance_code = 'P-990901'
ORDER BY s.seat_id;

INSERT INTO booking (booking_code, customer_id, performance_id, channel)
SELECT 'B-9909' || lpad(i::text, 2, '0'), (SELECT min(customer_id) FROM customer), p.performance_id, 'ONLINE'
FROM performance p, generate_series(11, 30) i
WHERE p.performance_code = 'P-990901';

INSERT INTO promo_code (code, description, discount_pct, valid_from, valid_to, max_redemptions)
SELECT x.code, 'concurrency experiment G2.4, part ' || x.part, 10, now() - interval '1 day', now() + interval '1 day', 2
FROM (VALUES ('LASTRC', 1), ('LASTRR', 2), ('LASTSER', 3), ('LASTFIX', 4)) x(code, part);

-- the first use of each code (trigger 7 checks it)
INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct)
SELECT b.booking_id, pc.promo_code_id, pc.discount_pct
FROM (VALUES ('B-990921', 'LASTRC'), ('B-990922', 'LASTRR'),
             ('B-990923', 'LASTSER'), ('B-990924', 'LASTFIX')) x(booking_code, code)
JOIN booking b     ON b.booking_code = x.booking_code
JOIN promo_code pc ON pc.code = x.code;

COMMIT;

SELECT p.performance_code, p.seats_remaining,
       (SELECT count(*) FROM booking b WHERE b.performance_id = p.performance_id) AS bookings,
       (SELECT string_agg(pc.code || ' ' || promo_uses_left(pc.promo_code_id) || ' left', ', ' ORDER BY pc.code)
        FROM promo_code pc WHERE pc.code LIKE 'LAST%') AS promo_codes
FROM performance p
WHERE p.performance_code = 'P-990901';
