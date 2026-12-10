-- seat_history_fixture.sql
-- A tiny, self-contained data set for testing sql/08_checks.sql in a
-- separate database (see run_seat_history_fixture.sh). It is valid: every
-- rule of Part 1 holds. It goes through triggers 1-3 like the real seed.
--
--   1 venue, 1 hall, 1 section (CAT1) with 4 seats, 1 concert,
--   1 performance whose seat map is opened through trigger 1,
--   1 customer with 1 HELD booking for seat A-1 (A-1 is HELD by it).

SET search_path = ticket;
SET timezone = 'Europe/Istanbul';

BEGIN;

INSERT INTO ticket_category (category_code, name, rank_order) VALUES ('CAT1', 'Category 1', 1);
INSERT INTO venue (venue_code, name, city, address) VALUES ('FIX-01', 'Fixture Hall', 'İzmir', 'Test Sok. No:1');
INSERT INTO hall (venue_id, hall_code, name) SELECT venue_id, 'FIX01-H1', 'Main Hall' FROM venue;
INSERT INTO section (hall_id, section_code, name, category_code) SELECT hall_id, 'PAR', 'Stalls', 'CAT1' FROM hall;
INSERT INTO seat (section_id, row_label, seat_number)
SELECT section_id, 'A', n FROM section, generate_series(1, 4) n;

INSERT INTO organizer (name, kind, tax_no, email, phone, city, commission_rate, contract_fee, contract_start, contract_end)
VALUES ('Fixture Productions', 'PROMOTER', '1234567890', 'info@fixture.example', '+902320000000', 'İzmir',
        10, 1000, DATE '2026-01-01', DATE '2026-12-31');
INSERT INTO event (event_code, organizer_id, title, kind, duration_min)
SELECT 'E-900', organizer_id, 'Fixture Concert', 'CONCERT', 90 FROM organizer;
INSERT INTO concert (event_id, artist, genre) SELECT event_id, 'Test Band', 'Rock' FROM event;

INSERT INTO performance (performance_code, event_id, hall_id, starts_at, ends_at)
SELECT 'P-9001', event_id, (SELECT hall_id FROM hall),
       TIMESTAMPTZ '2026-06-20 21:00+03', TIMESTAMPTZ '2026-06-20 22:30+03'
FROM event;
INSERT INTO price_list (performance_id, category_code, price) SELECT performance_id, 'CAT1', 500 FROM performance;

-- Sales open on 1 May: one (none) -> AVAILABLE row per seat (trigger 1).
INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, reason)
SELECT p.performance_id, s.seat_id, 'AVAILABLE', TIMESTAMPTZ '2026-05-01 10:00+03', 'sales opened'
FROM performance p, seat s ORDER BY s.seat_id;

INSERT INTO customer (first_name, last_name, email, city, registered_at)
VALUES ('Deniz', 'Test', 'deniz.test@example.com', 'İzmir', TIMESTAMPTZ '2026-04-01 12:00+03');

-- Booking B-900001 holds seat A-1 (trigger 3 prices the line, trigger 1 moves the seat).
INSERT INTO booking (booking_code, customer_id, performance_id, channel, hold_started_at)
SELECT 'B-900001', c.customer_id, p.performance_id, 'ONLINE', TIMESTAMPTZ '2026-06-01 18:00+03'
FROM customer c, performance p;
INSERT INTO booking_line (booking_id, seat_id)
SELECT b.booking_id, s.seat_id FROM booking b, seat s WHERE s.row_label = 'A' AND s.seat_number = 1;
INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, changed_at, reason)
SELECT b.performance_id, bl.seat_id, 'HELD', b.booking_id, b.hold_started_at, 'seat held'
FROM booking b JOIN booking_line bl USING (booking_id);

COMMIT;
