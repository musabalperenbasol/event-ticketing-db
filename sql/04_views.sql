-- 04_views.sql
-- Views of the Ladin Tickets database:
--   v_seat_availability    seat counts per performance and an almost-sold-out flag
--   v_open_bookings        HELD and CONFIRMED bookings of performances not started yet
--   v_monthly_sales        ticket sales per month
--   v_booking_balance      total, paid, refunded and outstanding per booking
--   v_organizer_directory  organizers WITHOUT the confidential contract terms (BR12)
--   v_box_office_staff     updatable view WITH CHECK OPTION (box-office clerks only)
--   v_audit_log            audit log WITHOUT the values of the confidential contract terms (BR11, BR12)
--
-- The views are created before the seed; they hold no data of their own.
-- The rejected update through v_box_office_staff is shown by
-- sql/09_view_check_option.sql, which the build runs after the seed.

SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- v_seat_availability (BR1, BR6)
-- One row per performance. The counts come from the current seat statuses
-- (performance_seat); seats_remaining is the stored balance kept by trigger 1,
-- shown next to the counted AVAILABLE seats so that both can be compared.
-- almost_sold_out: at least 90 % of the hall's seats are SOLD.
-- ---------------------------------------------------------------------------
CREATE VIEW v_seat_availability AS
SELECT p.performance_id,
       p.performance_code,
       e.event_code,
       e.title                                               AS event_title,
       e.kind                                                AS event_kind,
       v.city,
       h.hall_code,
       p.starts_at,
       count(ps.seat_id)                                     AS capacity,
       count(*) FILTER (WHERE ps.status = 'AVAILABLE')       AS available,
       count(*) FILTER (WHERE ps.status = 'HELD')            AS held,
       count(*) FILTER (WHERE ps.status = 'SOLD')            AS sold,
       count(*) FILTER (WHERE ps.status = 'BLOCKED')         AS blocked,
       p.seats_remaining,
       round(100.0 * count(*) FILTER (WHERE ps.status = 'SOLD')
             / nullif(count(ps.seat_id), 0), 1)              AS sold_pct,
       coalesce(count(*) FILTER (WHERE ps.status = 'SOLD')
                >= 0.9 * nullif(count(ps.seat_id), 0), false) AS almost_sold_out
FROM performance p
JOIN event e  ON e.event_id = p.event_id
JOIN hall h   ON h.hall_id = p.hall_id
JOIN venue v  ON v.venue_id = h.venue_id
LEFT JOIN performance_seat ps ON ps.performance_id = p.performance_id
GROUP BY p.performance_id, e.event_id, h.hall_id, v.venue_id;

COMMENT ON VIEW v_seat_availability IS
  'Per performance: capacity, available, held, sold and blocked seats; almost_sold_out = sold >= 90 % of capacity.';

-- ---------------------------------------------------------------------------
-- v_open_bookings (BR2, BR3)
-- Bookings that still matter for the box office and the door: HELD or
-- CONFIRMED, for a performance that has not started at the moment of the
-- query (now()). For a HELD booking, hold_expires_at is the end of its
-- 10-minute hold; hold_expired says whether that time has already passed
-- (such a booking can no longer be confirmed and waits to be expired).
-- ---------------------------------------------------------------------------
CREATE VIEW v_open_bookings AS
SELECT b.booking_id,
       b.booking_code,
       b.status,
       b.channel,
       c.customer_id,
       c.first_name || ' ' || c.last_name                    AS customer_name,
       p.performance_code,
       e.title                                               AS event_title,
       v.city,
       p.starts_at,
       (SELECT count(*) FROM booking_line bl WHERE bl.booking_id = b.booking_id) AS tickets,
       b.total_amount,
       b.hold_started_at,
       b.confirmed_at,
       CASE WHEN b.status = 'HELD' THEN b.hold_started_at + interval '10 minutes' END AS hold_expires_at,
       b.status = 'HELD' AND b.hold_started_at + interval '10 minutes' < now()       AS hold_expired
FROM booking b
JOIN customer c    ON c.customer_id = b.customer_id
JOIN performance p ON p.performance_id = b.performance_id
JOIN event e       ON e.event_id = p.event_id
JOIN hall h        ON h.hall_id = p.hall_id
JOIN venue v       ON v.venue_id = h.venue_id
WHERE b.status IN ('HELD', 'CONFIRMED')
  AND p.starts_at > now();

COMMENT ON VIEW v_open_bookings IS
  'HELD and CONFIRMED bookings of performances that have not started yet (relative to now()).';

-- ---------------------------------------------------------------------------
-- v_monthly_sales (BR9)
-- One row per month in which bookings were confirmed. A sale is a booking
-- that is CONFIRMED or CHECKED_IN now (cancelled bookings are not sales),
-- counted in the month of its confirmation (Istanbul time, the database
-- time zone).
--   ticket_revenue  sum of the line prices (price at booking time, BR4)
--   discount        promo discounts, rounded per booking as in booking_total()
--   net_sales       ticket_revenue - discount (the organizers' ticket income)
--   service_fees    10.00 TRY per ticket
--   gross_total     sum of the booking totals incl. fees and 20 % VAT
-- ---------------------------------------------------------------------------
CREATE VIEW v_monthly_sales AS
WITH sale AS (
  SELECT b.booking_id,
         date_trunc('month', b.confirmed_at)::date            AS month,
         b.total_amount,
         l.tickets,
         l.subtotal,
         round(l.subtotal * coalesce(pr.discount_pct, 0) / 100, 2) AS discount
  FROM booking b
  JOIN (SELECT booking_id, count(*) AS tickets, sum(unit_price) AS subtotal
        FROM booking_line GROUP BY booking_id) l ON l.booking_id = b.booking_id
  LEFT JOIN promo_redemption pr ON pr.booking_id = b.booking_id
  WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
)
SELECT month,
       count(*)                          AS bookings,
       sum(tickets)                      AS tickets,
       sum(subtotal)                     AS ticket_revenue,
       sum(discount)                     AS discount,
       sum(subtotal - discount)          AS net_sales,
       10.00 * sum(tickets)              AS service_fees,
       sum(total_amount)                 AS gross_total,
       round(avg(total_amount), 2)       AS avg_booking_value
FROM sale
GROUP BY month;

COMMENT ON VIEW v_monthly_sales IS
  'Per month of confirmation: confirmed bookings, tickets, ticket revenue, discounts, net sales, fees, gross total incl. VAT.';

-- ---------------------------------------------------------------------------
-- v_booking_balance (BR8, BR9)
-- One row per booking.
--   paid         sum of its payments          (BR9: never above total_amount)
--   refunded     sum of its refunds           (BR8: never above paid)
--   net_paid     paid - refunded = money Ladin keeps for this booking
--   outstanding  what the customer still owes: total - paid for a live
--                booking (HELD, CONFIRMED, CHECKED_IN), 0 for an EXPIRED or
--                CANCELLED one (nothing more is due; a cancellation fee is
--                the part of the payment that was not refunded)
-- ---------------------------------------------------------------------------
CREATE VIEW v_booking_balance AS
SELECT b.booking_id,
       b.booking_code,
       b.status,
       b.customer_id,
       b.performance_id,
       b.total_amount,
       coalesce(pa.paid, 0)                                   AS paid,
       coalesce(rf.refunded, 0)                               AS refunded,
       coalesce(pa.paid, 0) - coalesce(rf.refunded, 0)        AS net_paid,
       CASE WHEN b.status IN ('HELD', 'CONFIRMED', 'CHECKED_IN')
            THEN b.total_amount - coalesce(pa.paid, 0)
            ELSE 0 END::numeric(12,2)                         AS outstanding
FROM booking b
LEFT JOIN (SELECT booking_id, sum(amount) AS paid     FROM payment GROUP BY booking_id) pa
       ON pa.booking_id = b.booking_id
LEFT JOIN (SELECT booking_id, sum(amount) AS refunded FROM refund  GROUP BY booking_id) rf
       ON rf.booking_id = b.booking_id;

COMMENT ON VIEW v_booking_balance IS
  'Per booking: total, paid, refunded, net paid and outstanding amount.';

-- ---------------------------------------------------------------------------
-- v_organizer_directory (BR12)
-- Every organizer column except the confidential contract terms
-- commission_rate and contract_fee. Roles other than finance_officer and
-- ticket_admin read organizers only through this view (05_security.sql).
-- ---------------------------------------------------------------------------
CREATE VIEW v_organizer_directory AS
SELECT organizer_id,
       name,
       kind,
       tax_no,
       email,
       phone,
       city,
       contract_start,
       contract_end
FROM organizer;

COMMENT ON VIEW v_organizer_directory IS
  'Organizers without the confidential columns commission_rate and contract_fee (BR12).';

-- ---------------------------------------------------------------------------
-- v_box_office_staff: updatable view WITH CHECK OPTION
-- The staff members who work as box-office clerks, for the venue managers who
-- keep their contact data and venue up to date. It is a simple one-table view,
-- so PostgreSQL can update and insert through it. WITH CHECK OPTION rejects
-- every insert or update whose new row would not be visible in the view, i.e.
-- any row with a job other than BOX_OFFICE_CLERK. A new row gets that job by
-- default. Demonstration: sql/09_view_check_option.sql.
-- ---------------------------------------------------------------------------
CREATE VIEW v_box_office_staff AS
SELECT staff_id,
       staff_no,
       first_name,
       last_name,
       email,
       phone,
       job,
       venue_id,
       supervisor_id,
       hired_on
FROM staff
WHERE job = 'BOX_OFFICE_CLERK'
WITH CHECK OPTION;

ALTER VIEW v_box_office_staff ALTER COLUMN job SET DEFAULT 'BOX_OFFICE_CLERK';

COMMENT ON VIEW v_box_office_staff IS
  'Box-office clerks; updatable, WITH CHECK OPTION keeps every row a BOX_OFFICE_CLERK.';

-- ---------------------------------------------------------------------------
-- v_audit_log (BR11, BR12)
-- The audit log for the auditor role. The auditor must see every change, but
-- the values of commission_rate and contract_fee may only be read by finance
-- officers and administrators (BR12). So the view drops those two keys from
-- old_data / new_data and lists in changed_columns which audited columns
-- changed: a change of a contract term stays visible, its value does not.
-- ---------------------------------------------------------------------------
CREATE VIEW v_audit_log AS
SELECT a.audit_id,
       a.table_name,
       a.operation,
       a.row_key,
       a.old_data - ARRAY['commission_rate', 'contract_fee'] AS old_data,
       a.new_data - ARRAY['commission_rate', 'contract_fee'] AS new_data,
       ARRAY(SELECT k
             FROM jsonb_object_keys(coalesce(a.new_data, a.old_data)) k
             WHERE a.old_data -> k IS DISTINCT FROM a.new_data -> k
             ORDER BY k) AS changed_columns,
       a.changed_by,
       a.changed_at
FROM audit_log a;

COMMENT ON VIEW v_audit_log IS
  'Audit log with the values of commission_rate and contract_fee removed (BR12); changed_columns names what changed.';
