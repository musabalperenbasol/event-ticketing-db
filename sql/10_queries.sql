-- 10_queries.sql
-- The 20 queries of scenario S4 (Ladin Tickets). Each one is a single SELECT
-- (CTEs allowed). The comment above each query states the business question
-- and the number of rows it returns on the sample data of sql/06_seed.sql.
--
-- Conventions used by several queries:
--   * a "sale" / "ticket sold" is a booking that is CONFIRMED or CHECKED_IN
--     now (expired and cancelled bookings are not sales), and each of its
--     booking lines is one ticket;
--   * ticket revenue = sum of the line prices (the price at booking time, BR4);
--   * the sample data is simulated up to 10 Dec 2026 12:00; queries about
--     "the last days of the data" take the latest booking activity in the
--     data as their reference time, not now(), so that their result does not
--     change from day to day.
--
-- Run:  psql -d ticketing -f sql/10_queries.sql

SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- Query 1
-- Question: For every event, how many performances does it have, how many
--           tickets were sold and how much ticket revenue did it make
--           (CONFIRMED and CHECKED_IN bookings only)? Events without any
--           sale are listed with 0.
-- Expected: 40 rows (one per event).
-- ---------------------------------------------------------------------------
SELECT e.event_code,
       e.title,
       e.kind,
       (SELECT count(*) FROM performance p WHERE p.event_id = e.event_id) AS performances,
       count(bl.seat_id)                                                   AS tickets_sold,
       coalesce(sum(bl.unit_price), 0)                                     AS ticket_revenue
FROM event e
LEFT JOIN performance p  ON p.event_id = e.event_id
LEFT JOIN booking b      ON b.performance_id = p.performance_id
                        AND b.status IN ('CONFIRMED', 'CHECKED_IN')
LEFT JOIN booking_line bl ON bl.booking_id = b.booking_id
GROUP BY e.event_id
ORDER BY ticket_revenue DESC, e.event_code;

-- ---------------------------------------------------------------------------
-- Query 2
-- Question: Which performances have fewer remaining (AVAILABLE) seats than
--           10 % of their hall's capacity? Show the event, the venue's city
--           and the organizer.
-- Capacity = number of seats in the hall; remaining = the stored balance
-- performance.seats_remaining (kept equal to the AVAILABLE seats, BR6).
-- Expected: 4 rows.
-- ---------------------------------------------------------------------------
SELECT p.performance_code,
       p.starts_at,
       e.title          AS event_title,
       v.city,
       h.hall_code,
       o.name           AS organizer,
       p.seats_remaining,
       cap.capacity,
       round(100.0 * p.seats_remaining / cap.capacity, 1) AS remaining_pct
FROM performance p
JOIN event e     ON e.event_id = p.event_id
JOIN organizer o ON o.organizer_id = e.organizer_id
JOIN hall h      ON h.hall_id = p.hall_id
JOIN venue v     ON v.venue_id = h.venue_id
JOIN (SELECT sc.hall_id, count(*) AS capacity
      FROM section sc JOIN seat s ON s.section_id = sc.section_id
      GROUP BY sc.hall_id) cap ON cap.hall_id = p.hall_id
WHERE p.seats_remaining < 0.10 * cap.capacity
ORDER BY remaining_pct, p.performance_code;

-- ---------------------------------------------------------------------------
-- Query 3a  (LEFT JOIN ... IS NULL)
-- Question: Which customers have never had a confirmed booking? A booking
--           counts as confirmed if it was ever confirmed (confirmed_at is
--           set), also when it was cancelled afterwards.
-- Expected: 55 rows.
-- ---------------------------------------------------------------------------
SELECT c.customer_id, c.first_name, c.last_name, c.city, c.registered_at
FROM customer c
LEFT JOIN booking b ON b.customer_id = c.customer_id
                   AND b.confirmed_at IS NOT NULL
WHERE b.booking_id IS NULL
ORDER BY c.last_name, c.first_name, c.customer_id;

-- ---------------------------------------------------------------------------
-- Query 3b  (NOT EXISTS)
-- Question: the same as 3a, written with NOT EXISTS.
-- Expected: 55 rows (the same customers as 3a).
-- ---------------------------------------------------------------------------
SELECT c.customer_id, c.first_name, c.last_name, c.city, c.registered_at
FROM customer c
WHERE NOT EXISTS (SELECT 1
                  FROM booking b
                  WHERE b.customer_id = c.customer_id
                    AND b.confirmed_at IS NOT NULL)
ORDER BY c.last_name, c.first_name, c.customer_id;

-- ---------------------------------------------------------------------------
-- Query 4
-- Question: What were the net ticket sales in each month of 2026, with the
--           number of confirmed bookings and the average booking value?
-- A booking is counted in the month of its confirmation. Net ticket sales =
-- line prices - promo discount (without service fee and VAT, i.e. the
-- ticket income); the average booking value is the average booking total
-- the customer pays (with fee and VAT). Months without sales would show 0.
-- Expected: 12 rows (January - December 2026).
-- ---------------------------------------------------------------------------
WITH sale AS (
  SELECT date_trunc('month', b.confirmed_at)::date AS month,
         b.total_amount,
         l.subtotal - round(l.subtotal * coalesce(pr.discount_pct, 0) / 100, 2) AS net_amount
  FROM booking b
  JOIN (SELECT booking_id, sum(unit_price) AS subtotal
        FROM booking_line GROUP BY booking_id) l ON l.booking_id = b.booking_id
  LEFT JOIN promo_redemption pr ON pr.booking_id = b.booking_id
  WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
    AND b.confirmed_at >= TIMESTAMPTZ '2026-01-01 00:00+03'
    AND b.confirmed_at <  TIMESTAMPTZ '2027-01-01 00:00+03'
)
SELECT to_char(m.month, 'YYYY-MM')           AS month,
       count(s.month)                        AS confirmed_bookings,
       coalesce(sum(s.net_amount), 0)        AS net_ticket_sales,
       round(avg(s.total_amount), 2)         AS avg_booking_value
FROM generate_series(DATE '2026-01-01', DATE '2026-12-01', interval '1 month') AS m(month)
LEFT JOIN sale s ON s.month = m.month
GROUP BY m.month
ORDER BY m.month;

-- ---------------------------------------------------------------------------
-- Query 5  (window function)
-- Question: In each city, which are the top 3 events by tickets sold? Ties
--           share a rank, so a city can show more than 3 events.
-- The city is the city of the venue where the tickets were sold (an event
-- can play in several cities and is ranked in each of them separately).
-- Expected: 18 rows (3 in each of the 6 cities).
-- ---------------------------------------------------------------------------
WITH sold AS (
  SELECT v.city, e.event_code, e.title, count(*) AS tickets_sold
  FROM booking b
  JOIN booking_line bl ON bl.booking_id = b.booking_id
  JOIN performance p   ON p.performance_id = b.performance_id
  JOIN event e         ON e.event_id = p.event_id
  JOIN hall h          ON h.hall_id = p.hall_id
  JOIN venue v         ON v.venue_id = h.venue_id
  WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
  GROUP BY v.city, e.event_id
),
ranked AS (
  SELECT sold.*, rank() OVER (PARTITION BY city ORDER BY tickets_sold DESC) AS city_rank
  FROM sold
)
SELECT city, city_rank, event_code, title, tickets_sold
FROM ranked
WHERE city_rank <= 3
ORDER BY city, city_rank, event_code;

-- ---------------------------------------------------------------------------
-- Query 6  (HAVING with a subquery)
-- Question: Which box-office clerks sold more than the average box-office
--           clerk? Sales = totals of the CONFIRMED / CHECKED_IN bookings the
--           clerk recorded. The average is taken over all staff with job
--           BOX_OFFICE_CLERK, also those who sold nothing.
-- Expected: 2 rows.
-- ---------------------------------------------------------------------------
SELECT st.staff_no,
       st.first_name || ' ' || st.last_name AS clerk,
       v.city,
       count(*)                             AS bookings,
       sum(b.total_amount)                  AS total_sales
FROM staff st
JOIN booking b  ON b.clerk_id = st.staff_id
               AND b.status IN ('CONFIRMED', 'CHECKED_IN')
LEFT JOIN venue v ON v.venue_id = st.venue_id
WHERE st.job = 'BOX_OFFICE_CLERK'
GROUP BY st.staff_id, v.city
HAVING sum(b.total_amount) > (
  SELECT avg(coalesce(per_clerk.sales, 0))
  FROM staff c
  LEFT JOIN (SELECT clerk_id, sum(total_amount) AS sales
             FROM booking
             WHERE status IN ('CONFIRMED', 'CHECKED_IN')
             GROUP BY clerk_id) per_clerk ON per_clerk.clerk_id = c.staff_id
  WHERE c.job = 'BOX_OFFICE_CLERK')
ORDER BY total_sales DESC;

-- ---------------------------------------------------------------------------
-- Query 7
-- Question: Which events sold no ticket in the last 90 days of the data?
-- "Sold" = a booking confirmed in that window that is still CONFIRMED or
-- CHECKED_IN. The end of the data is the latest confirmation in the data
-- (10 Dec 2026); the window is the 90 days before it.
-- Expected: 19 rows.
-- ---------------------------------------------------------------------------
WITH data_end AS (
  SELECT max(confirmed_at) AS at FROM booking
)
SELECT e.event_code,
       e.title,
       e.kind,
       (SELECT max(b.confirmed_at)
        FROM booking b JOIN performance p ON p.performance_id = b.performance_id
        WHERE p.event_id = e.event_id AND b.status IN ('CONFIRMED', 'CHECKED_IN')) AS last_sale
FROM event e, data_end d
WHERE NOT EXISTS (SELECT 1
                  FROM booking b
                  JOIN performance p ON p.performance_id = b.performance_id
                  WHERE p.event_id = e.event_id
                    AND b.status IN ('CONFIRMED', 'CHECKED_IN')
                    AND b.confirmed_at >  d.at - interval '90 days'
                    AND b.confirmed_at <= d.at)
ORDER BY last_sale NULLS FIRST, e.event_code;

-- ---------------------------------------------------------------------------
-- Query 8  (consistency check)
-- Question: Which bookings have a stored total that differs from the total
--           computed from their lines, promo discount, service fee and VAT?
-- The formula is written out here (not via booking_total()), so the stored
-- totals are compared with an independent computation:
--   (sum of line prices - round(sum * discount %, 2) + 10.00 per ticket) * 1.20
-- Expected: 0 rows.
-- ---------------------------------------------------------------------------
WITH computed AS (
  SELECT b.booking_id,
         round((coalesce(l.subtotal, 0)
                - round(coalesce(l.subtotal, 0) * coalesce(pr.discount_pct, 0) / 100, 2)
                + 10.00 * coalesce(l.tickets, 0)) * 1.20, 2) AS computed_total
  FROM booking b
  LEFT JOIN (SELECT booking_id, sum(unit_price) AS subtotal, count(*) AS tickets
             FROM booking_line GROUP BY booking_id) l ON l.booking_id = b.booking_id
  LEFT JOIN promo_redemption pr ON pr.booking_id = b.booking_id
)
SELECT b.booking_code, b.status, b.total_amount, c.computed_total,
       b.total_amount - c.computed_total AS difference
FROM booking b
JOIN computed c ON c.booking_id = b.booking_id
WHERE b.total_amount <> c.computed_total
ORDER BY b.booking_code;

-- ---------------------------------------------------------------------------
-- Query 9
-- Question: For the performances in December 2026, how many sections have at
--           least one SOLD seat and how many sections have an usher? Show
--           only the performances that are short of ushers (fewer sections
--           with an usher than sections with sold seats).
-- Expected: 9 rows.
-- ---------------------------------------------------------------------------
SELECT p.performance_code,
       p.starts_at,
       e.title AS event_title,
       h.hall_code,
       (SELECT count(DISTINCT s.section_id)
        FROM performance_seat ps JOIN seat s ON s.seat_id = ps.seat_id
        WHERE ps.performance_id = p.performance_id AND ps.status = 'SOLD') AS sections_with_sold_seats,
       (SELECT count(*)
        FROM usher_assignment ua
        WHERE ua.performance_id = p.performance_id)                         AS sections_with_usher
FROM performance p
JOIN event e ON e.event_id = p.event_id
JOIN hall h  ON h.hall_id = p.hall_id
WHERE p.starts_at >= TIMESTAMPTZ '2026-12-01 00:00+03'
  AND p.starts_at <  TIMESTAMPTZ '2027-01-01 00:00+03'
  AND (SELECT count(*) FROM usher_assignment ua WHERE ua.performance_id = p.performance_id)
    < (SELECT count(DISTINCT s.section_id)
       FROM performance_seat ps JOIN seat s ON s.seat_id = ps.seat_id
       WHERE ps.performance_id = p.performance_id AND ps.status = 'SOLD')
ORDER BY p.starts_at;

-- ---------------------------------------------------------------------------
-- Query 10
-- Question: For each event and ticket category, what is the cheapest price
--           over all the event's performances, and how much does it differ
--           from the price at the event's first performance (premiere)?
-- premiere_price - cheapest_price is 0 when the premiere was the cheapest.
-- Expected: 160 rows (40 events x 4 categories: every event has a price for all four).
-- ---------------------------------------------------------------------------
WITH premiere AS (
  SELECT DISTINCT ON (event_id) event_id, performance_id
  FROM performance
  ORDER BY event_id, starts_at, performance_id
)
SELECT e.event_code,
       e.title,
       pl.category_code,
       min(pl.price)                                        AS cheapest_price,
       prem.price                                           AS premiere_price,
       prem.price - min(pl.price)                           AS premiere_minus_cheapest
FROM event e
JOIN performance p  ON p.event_id = e.event_id
JOIN price_list pl  ON pl.performance_id = p.performance_id
JOIN ticket_category tc ON tc.category_code = pl.category_code
LEFT JOIN premiere pr ON pr.event_id = e.event_id
LEFT JOIN price_list prem ON prem.performance_id = pr.performance_id
                         AND prem.category_code = pl.category_code
GROUP BY e.event_id, pl.category_code, tc.rank_order, prem.price
ORDER BY e.event_code, tc.rank_order;

-- ---------------------------------------------------------------------------
-- Query 11  (self-join)
-- Question: List every staff member with the name of their supervisor and
--           the headcount of the place they work at (their venue, or the
--           head office for staff without a venue).
-- The supervisor is found by joining staff to itself; staff at the top of
-- the hierarchy have no supervisor and are kept (LEFT JOIN).
-- Expected: 35 rows (one per staff member).
-- ---------------------------------------------------------------------------
SELECT s.staff_no,
       s.first_name || ' ' || s.last_name           AS staff_name,
       s.job,
       coalesce(v.venue_code, 'HEAD OFFICE')        AS workplace,
       sup.staff_no                                 AS supervisor_no,
       sup.first_name || ' ' || sup.last_name       AS supervisor_name,
       count(*) OVER (PARTITION BY s.venue_id)      AS workplace_headcount
FROM staff s
LEFT JOIN staff sup ON sup.staff_id = s.supervisor_id
LEFT JOIN venue v   ON v.venue_id = s.venue_id
ORDER BY workplace, s.staff_no;

-- ---------------------------------------------------------------------------
-- Query 12
-- Question: Which promo codes have used more than 80 % of their maximum
--           number of redemptions?
-- Expected: 1 row (CAZ20, fully used: 15 of 15). YAZ26 is close with 30 of
-- 40 (75 %) and is not listed.
-- ---------------------------------------------------------------------------
SELECT pc.code,
       pc.description,
       pc.discount_pct,
       pc.max_redemptions,
       count(pr.booking_id)                                          AS redemptions,
       round(100.0 * count(pr.booking_id) / pc.max_redemptions, 1)   AS used_pct
FROM promo_code pc
LEFT JOIN promo_redemption pr ON pr.promo_code_id = pc.promo_code_id
GROUP BY pc.promo_code_id
HAVING count(pr.booking_id) > 0.80 * pc.max_redemptions
ORDER BY used_pct DESC, pc.code;

-- ---------------------------------------------------------------------------
-- Query 13
-- Question: How many days in advance do customers book? Average number of
--           days from booking to performance, per event kind (concert,
--           theatre, film) and per quarter.
-- Booking time = start of the hold; sales only (CONFIRMED / CHECKED_IN).
-- The quarter is the quarter of the performance date.
-- Expected: 12 rows (3 kinds x 4 quarters of 2026).
-- ---------------------------------------------------------------------------
SELECT e.kind,
       extract(year FROM p.starts_at)::int || '-Q' || extract(quarter FROM p.starts_at) AS quarter,
       count(*)                                                                         AS bookings,
       round(avg(extract(epoch FROM p.starts_at - b.hold_started_at) / 86400)::numeric, 1) AS avg_days_ahead
FROM booking b
JOIN performance p ON p.performance_id = b.performance_id
JOIN event e       ON e.event_id = p.event_id
WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
GROUP BY e.kind, 2
ORDER BY e.kind, quarter;

-- ---------------------------------------------------------------------------
-- Query 14  (relational division, NOT EXISTS ... NOT EXISTS)
-- Question: Which ushers have been assigned to every section of hall
--           IST01-H2 (over all its performances)?
-- Read: there is no section of the hall for which no assignment of the
-- usher exists.
-- Expected: 1 row (S-011). Usher S-012 also works in IST01-H2 but has never
-- been assigned to one of its 3 sections.
-- ---------------------------------------------------------------------------
SELECT u.staff_no, u.first_name || ' ' || u.last_name AS usher
FROM staff u
WHERE u.job = 'USHER'
  AND NOT EXISTS (SELECT 1
                  FROM section sc
                  JOIN hall h ON h.hall_id = sc.hall_id
                  WHERE h.hall_code = 'IST01-H2'
                    AND NOT EXISTS (SELECT 1
                                    FROM usher_assignment ua
                                    WHERE ua.staff_id = u.staff_id
                                      AND ua.section_id = sc.section_id))
ORDER BY u.staff_no;

-- ---------------------------------------------------------------------------
-- Query 15  (EXCEPT and INTERSECT)
-- Question: Which cities have customers but no venue (possible new
--           markets), and which cities have both customers and a venue?
-- Expected: 11 rows (5 cities with customers only, 6 with both).
-- ---------------------------------------------------------------------------
SELECT 'customers only' AS city_group, city
FROM (SELECT city FROM customer
      EXCEPT
      SELECT city FROM venue) only_customers
UNION ALL
SELECT 'customers and venue', city
FROM (SELECT city FROM customer
      INTERSECT
      SELECT city FROM venue) both_kinds
ORDER BY city_group, city;

-- ---------------------------------------------------------------------------
-- Query 16  (ROLLUP)
-- Question: What is the ticket revenue per venue and hall, with a subtotal
--           for each venue and a grand total?
-- Ticket revenue = line prices of CONFIRMED / CHECKED_IN bookings.
-- Expected: 19 rows (12 halls + 6 venue subtotals + 1 grand total). The
-- grand total (2,611,830.00) equals the sum of the revenue column of Query 1.
-- ---------------------------------------------------------------------------
SELECT CASE WHEN grouping(v.venue_code) = 1 THEN 'ALL VENUES' ELSE v.venue_code END AS venue,
       CASE WHEN grouping(v.venue_code) = 1 THEN NULL
            WHEN grouping(h.hall_code) = 1  THEN 'venue total'
            ELSE h.hall_code END                                                 AS hall,
       count(*)                                                                  AS tickets_sold,
       sum(bl.unit_price)                                                        AS ticket_revenue
FROM booking b
JOIN booking_line bl ON bl.booking_id = b.booking_id
JOIN performance p   ON p.performance_id = b.performance_id
JOIN hall h          ON h.hall_id = p.hall_id
JOIN venue v         ON v.venue_id = h.venue_id
WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
GROUP BY ROLLUP (v.venue_code, h.hall_code)
ORDER BY grouping(v.venue_code), v.venue_code, grouping(h.hall_code), h.hall_code;

-- ---------------------------------------------------------------------------
-- Query 17
-- Question: Per month, what percentage of the tickets sold were sold within
--           the last 7 days before their performance?
-- Sold = booking confirmed and still CONFIRMED / CHECKED_IN; a ticket is a
-- booking line; the month is the month of the performance.
-- Expected: 12 rows (January - December 2026).
-- ---------------------------------------------------------------------------
SELECT to_char(date_trunc('month', p.starts_at), 'YYYY-MM')                     AS month,
       count(*)                                                                AS tickets_sold,
       count(*) FILTER (WHERE b.confirmed_at >= p.starts_at - interval '7 days') AS sold_last_7_days,
       round(100.0 * count(*) FILTER (WHERE b.confirmed_at >= p.starts_at - interval '7 days')
             / count(*), 1)                                                    AS pct_last_7_days
FROM booking b
JOIN booking_line bl ON bl.booking_id = b.booking_id
JOIN performance p   ON p.performance_id = b.performance_id
WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
GROUP BY 1
ORDER BY 1;

-- ---------------------------------------------------------------------------
-- Query 18  (ABC classification)
-- Question: Classify the events by their 2026 ticket revenue: A = the events
--           that make the top 80 % of the revenue, B = the next 15 %,
--           C = the rest (also events without revenue).
-- Events are sorted by revenue; an event's class is decided by the
-- cumulative share of the events before it, so the event that crosses the
-- 80 % (or 95 %) line still belongs to the higher class.
-- Expected: 40 rows (one per event): 18 in class A, 10 in B, 12 in C.
-- ---------------------------------------------------------------------------
WITH revenue AS (
  SELECT e.event_id, e.event_code, e.title,
         coalesce(sum(bl.unit_price), 0) AS ticket_revenue
  FROM event e
  LEFT JOIN performance p   ON p.event_id = e.event_id
                           AND p.starts_at >= TIMESTAMPTZ '2026-01-01 00:00+03'
                           AND p.starts_at <  TIMESTAMPTZ '2027-01-01 00:00+03'
  LEFT JOIN booking b       ON b.performance_id = p.performance_id
                           AND b.status IN ('CONFIRMED', 'CHECKED_IN')
  LEFT JOIN booking_line bl ON bl.booking_id = b.booking_id
  GROUP BY e.event_id
),
cumulative AS (
  SELECT r.*,
         100.0 * sum(ticket_revenue) OVER (ORDER BY ticket_revenue DESC, event_code)
               / sum(ticket_revenue) OVER ()                                AS cum_pct,
         100.0 * ticket_revenue / sum(ticket_revenue) OVER ()               AS share_pct
  FROM revenue r
)
SELECT event_code,
       title,
       ticket_revenue,
       round(share_pct, 2) AS share_pct,
       round(cum_pct, 2)   AS cumulative_pct,
       CASE WHEN cum_pct - share_pct < 80 THEN 'A'
            WHEN cum_pct - share_pct < 95 THEN 'B'
            ELSE 'C' END   AS abc_class
FROM cumulative
ORDER BY ticket_revenue DESC, event_code;

-- ---------------------------------------------------------------------------
-- Query 19  (running total)
-- Question: Show the seat status history of performance P-0006 in time
--           order, with the number of available seats after each change.
-- A change into AVAILABLE adds one seat, a change out of AVAILABLE removes
-- one. The last row equals the stored performance.seats_remaining (134).
-- Expected: 146 rows (138 "sales opened" rows and 8 changes from bookings).
-- ---------------------------------------------------------------------------
SELECT h.changed_at,
       h.history_id,
       s.section_id,
       s.row_label || s.seat_number                         AS seat,
       h.old_status,
       h.new_status,
       b.booking_code,
       h.reason,
       sum(CASE WHEN h.new_status = 'AVAILABLE' THEN 1 ELSE 0 END
         - CASE WHEN h.old_status = 'AVAILABLE' THEN 1 ELSE 0 END)
         OVER (ORDER BY h.changed_at, h.history_id)         AS available_after
FROM seat_status_history h
JOIN performance p ON p.performance_id = h.performance_id
JOIN seat s        ON s.seat_id = h.seat_id
LEFT JOIN booking b ON b.booking_id = h.booking_id
WHERE p.performance_code = 'P-0006'
ORDER BY h.changed_at, h.history_id;

-- ---------------------------------------------------------------------------
-- Query 20
-- Question: Which tickets were checked in after their performance had
--           started? Show the minutes late and the customer's total number
--           of late arrivals (over all their tickets).
-- Expected: 235 rows (tickets of 61 customers).
-- ---------------------------------------------------------------------------
SELECT c.customer_id,
       c.first_name || ' ' || c.last_name                                  AS customer,
       b.booking_code,
       ci.line_no,
       p.performance_code,
       p.starts_at,
       ci.checked_in_at,
       ci.gate,
       floor(extract(epoch FROM ci.checked_in_at - p.starts_at) / 60)::int AS minutes_late,
       count(*) OVER (PARTITION BY c.customer_id)                          AS customer_late_arrivals
FROM check_in ci
JOIN booking b     ON b.booking_id = ci.booking_id
JOIN performance p ON p.performance_id = b.performance_id
JOIN customer c    ON c.customer_id = b.customer_id
WHERE ci.checked_in_at > p.starts_at
ORDER BY customer_late_arrivals DESC, c.customer_id, ci.checked_in_at;
