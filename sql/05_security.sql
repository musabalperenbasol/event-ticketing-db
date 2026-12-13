-- 05_security.sql
-- Roles, privileges and SECURITY DEFINER settings (least privilege).
--
-- Seven group roles (NOLOGIN), one per actor of docs/requirements.md, and two
-- login users for the demo. People get privileges only through a group role.
--
--   ticket_admin       everything, except changing the insert-only history
--                      and audit log; owner of the SECURITY DEFINER routines
--   box_office_clerk   customers, bookings, payments, promo codes at the box
--                      office; seats only through the procedures
--   door_staff         who is booked for a performance; check-in only through
--                      check_in_ticket
--   event_planner      events, performances, price lists, blocking seats,
--                      usher assignments
--   finance_officer    reads money data and contract terms, records refunds
--   marketing_officer  promo codes and sales trends
--   auditor            reads everything, but not the values of the contract
--                      terms (BR12): organizer columns without them, and the
--                      audit log through v_audit_log
--
--   demo_box_office    LOGIN, member of box_office_clerk (staff S-033, ESK-01)
--   demo_door          LOGIN, member of door_staff       (staff S-034, ESK-01)
-- The login users get no password here; an administrator sets one with
-- \password (or the local pg_hba.conf allows them without one).
--
-- How the rules are kept even though roles are narrow:
--   * the procedures and all trigger functions are SECURITY DEFINER, owned by
--     ticket_admin, with a fixed search_path (ticket, pg_temp), so that no
--     object of another schema or of pg_temp can be slipped in. A clerk can
--     hold a seat with hold_seats without any privilege on the seat history
--     or on performance_seat, and cannot write them directly;
--   * helper routines that skip checks (take_seat) can only be run by the
--     procedures, never called directly;
--   * the user recorded in the history and the audit log is app_user()
--     (01_schema.sql), not the owner of the function;
--   * BR12: only finance_officer and ticket_admin can read commission_rate
--     and contract_fee; everybody else reads organizers through
--     v_organizer_directory (auditor: column privileges without those two).
-- sql/21_security_tests.sql shows an allowed and a denied action per role.

SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- Roles (00_reset.sql drops them before every build)
-- ---------------------------------------------------------------------------
-- A role kept by 00_reset.sql (still used by another database of the
-- cluster) is reused; its attributes are set again here.
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
      ('ticket_admin', 'NOLOGIN'), ('box_office_clerk', 'NOLOGIN'), ('door_staff', 'NOLOGIN'),
      ('event_planner', 'NOLOGIN'), ('finance_officer', 'NOLOGIN'), ('marketing_officer', 'NOLOGIN'),
      ('auditor', 'NOLOGIN'), ('demo_box_office', 'LOGIN'), ('demo_door', 'LOGIN')) v(name, login)
  LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.name) THEN
      EXECUTE format('CREATE ROLE %I', r.name);
    END IF;
    EXECUTE format('ALTER ROLE %I %s NOSUPERUSER NOCREATEDB NOCREATEROLE INHERIT NOREPLICATION NOBYPASSRLS',
                   r.name, r.login);
  END LOOP;
END
$$;

SET client_min_messages = warning;      -- no notice if the membership already exists
GRANT box_office_clerk TO demo_box_office;
GRANT door_staff       TO demo_door;
RESET client_min_messages;

COMMENT ON ROLE ticket_admin      IS 'Ladin Tickets: administrator (all data, owner of the SECURITY DEFINER routines)';
COMMENT ON ROLE box_office_clerk  IS 'Ladin Tickets: box-office clerk';
COMMENT ON ROLE door_staff        IS 'Ladin Tickets: door staff (check-in)';
COMMENT ON ROLE event_planner     IS 'Ladin Tickets: event planner';
COMMENT ON ROLE finance_officer   IS 'Ladin Tickets: finance officer (reads contract terms)';
COMMENT ON ROLE marketing_officer IS 'Ladin Tickets: marketing officer (promo codes)';
COMMENT ON ROLE auditor           IS 'Ladin Tickets: auditor (read only, contract term values hidden)';

-- ---------------------------------------------------------------------------
-- Nothing for PUBLIC
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
  EXECUTE format('GRANT CONNECT ON DATABASE %I TO ticket_admin, box_office_clerk, door_staff, '
                 'event_planner, finance_officer, marketing_officer, auditor', current_database());
END
$$;

REVOKE ALL ON SCHEMA ticket FROM PUBLIC;
REVOKE ALL ON ALL TABLES    IN SCHEMA ticket FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA ticket FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES  IN SCHEMA ticket FROM PUBLIC;
-- Routines created later in this schema (e.g. by the test scripts) are not
-- executable by PUBLIC either.
ALTER DEFAULT PRIVILEGES IN SCHEMA ticket REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

GRANT USAGE ON SCHEMA ticket TO ticket_admin, box_office_clerk, door_staff, event_planner,
                                finance_officer, marketing_officer, auditor;

-- app_user() is the default of changed_by, so every role that writes needs it.
GRANT EXECUTE ON FUNCTION app_user() TO ticket_admin, box_office_clerk, door_staff, event_planner,
                                        finance_officer, marketing_officer, auditor;

-- ---------------------------------------------------------------------------
-- ticket_admin: all data and routines; the history and the audit log stay
-- insert-only (BR6, BR11), also for the administrator.
-- ---------------------------------------------------------------------------
GRANT ALL ON ALL TABLES    IN SCHEMA ticket TO ticket_admin;
GRANT ALL ON ALL SEQUENCES IN SCHEMA ticket TO ticket_admin;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA ticket TO ticket_admin;
REVOKE UPDATE, DELETE, TRUNCATE ON seat_status_history, audit_log FROM ticket_admin;

-- ---------------------------------------------------------------------------
-- SECURITY DEFINER: the four procedures and every trigger function run as
-- ticket_admin with a fixed search_path.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS sig, p.prokind
    FROM pg_proc p
    WHERE p.pronamespace = 'ticket'::regnamespace
      AND (p.prorettype = 'trigger'::regtype
           OR p.proname IN ('hold_seats', 'confirm_booking', 'check_in_ticket', 'move_booking'))
  LOOP
    EXECUTE format('ALTER %s %s SECURITY DEFINER SET search_path = ticket, pg_temp',
                   CASE r.prokind WHEN 'p' THEN 'PROCEDURE' ELSE 'FUNCTION' END, r.sig);
    EXECUTE format('ALTER %s %s OWNER TO ticket_admin',
                   CASE r.prokind WHEN 'p' THEN 'PROCEDURE' ELSE 'FUNCTION' END, r.sig);
  END LOOP;
END
$$;

-- ---------------------------------------------------------------------------
-- Venue, hall, seat and event data that almost every role reads
-- ---------------------------------------------------------------------------
GRANT SELECT ON venue, hall, section, seat, ticket_category,
                event, concert, theatre_play, film_screening, performance, price_list
  TO box_office_clerk, event_planner, finance_officer, marketing_officer, auditor;

-- Organizers without the contract terms (BR12): the view for everybody.
GRANT SELECT ON v_organizer_directory
  TO box_office_clerk, door_staff, event_planner, finance_officer, marketing_officer, auditor;

-- Staff: names and jobs, not e-mail or phone.
GRANT SELECT (staff_id, staff_no, first_name, last_name, job, venue_id, supervisor_id)
  ON staff TO box_office_clerk, door_staff, event_planner;

-- ---------------------------------------------------------------------------
-- box_office_clerk
-- Seats are held, confirmed and moved only with the procedures (BR1, BR2,
-- BR7); the clerk cannot write seat statuses, lines or check-ins directly.
-- A booking is created HELD with its hold time set by the database; the
-- clerk can change its status only to cancel it (status, closed_at).
-- ---------------------------------------------------------------------------
GRANT SELECT ON performance_seat, customer, booking, booking_line, payment,
                promo_code, promo_redemption
  TO box_office_clerk;
GRANT SELECT ON v_seat_availability, v_open_bookings, v_booking_balance TO box_office_clerk;
GRANT INSERT (first_name, last_name, email, phone, city, birth_date) ON customer TO box_office_clerk;
GRANT UPDATE (email, phone, city) ON customer TO box_office_clerk;
GRANT INSERT (booking_code, customer_id, performance_id, channel, clerk_id) ON booking TO box_office_clerk;
GRANT UPDATE (status, closed_at) ON booking TO box_office_clerk;
GRANT INSERT (booking_id, amount, method, reference, clerk_id) ON payment TO box_office_clerk;
GRANT INSERT (booking_id, promo_code_id) ON promo_redemption TO box_office_clerk;
GRANT EXECUTE ON PROCEDURE hold_seats(integer, integer[]), confirm_booking(integer),
                           move_booking(integer, integer, integer[])
  TO box_office_clerk;
GRANT EXECUTE ON FUNCTION seat_map(integer), promo_uses_left(integer), booking_total(integer),
                          seat_label(integer)
  TO box_office_clerk;

-- ---------------------------------------------------------------------------
-- door_staff: who is booked for which seat of a performance; check-in only
-- with check_in_ticket (BR3). Customers by name only.
-- ---------------------------------------------------------------------------
GRANT SELECT ON venue, hall, section, seat, event, performance, check_in TO door_staff;
GRANT SELECT (booking_id, booking_code, customer_id, performance_id, status) ON booking TO door_staff;
GRANT SELECT (booking_id, line_no, seat_id) ON booking_line TO door_staff;
GRANT SELECT (customer_id, first_name, last_name) ON customer TO door_staff;
GRANT EXECUTE ON PROCEDURE check_in_ticket(integer, integer, text, integer) TO door_staff;
GRANT EXECUTE ON FUNCTION seat_label(integer) TO door_staff;

-- ---------------------------------------------------------------------------
-- event_planner: events, performances, price lists, ushers; blocks and
-- unblocks seats by inserting history rows. The history row cannot name a
-- booking or a time (column privileges), so the planner can only open,
-- block or unblock seats; trigger 1 checks the transition.
-- seats_remaining is not in the column list (derived, BR1).
-- ---------------------------------------------------------------------------
GRANT INSERT, UPDATE, DELETE ON event, concert, theatre_play, film_screening, price_list,
                                usher_assignment
  TO event_planner;
GRANT SELECT ON usher_assignment, performance_seat, seat_status_history TO event_planner;
GRANT INSERT (performance_code, event_id, hall_id, starts_at, ends_at) ON performance TO event_planner;
GRANT UPDATE (starts_at, ends_at, hall_id) ON performance TO event_planner;
GRANT DELETE ON performance TO event_planner;     -- only without bookings (BR10, RESTRICT)
GRANT INSERT (performance_id, seat_id, old_status, new_status, reason) ON seat_status_history
  TO event_planner;
GRANT SELECT ON v_seat_availability TO event_planner;
GRANT EXECUTE ON FUNCTION seat_map(integer), seat_label(integer) TO event_planner;

-- ---------------------------------------------------------------------------
-- finance_officer: money and contract terms (BR12), the audit log (BR11);
-- records refunds (BR8, checked by trigger 6).
-- ---------------------------------------------------------------------------
GRANT SELECT ON organizer, customer, booking, booking_line, payment, refund,
                promo_code, promo_redemption, audit_log
  TO finance_officer;
GRANT SELECT ON v_monthly_sales, v_booking_balance, v_audit_log TO finance_officer;
GRANT INSERT (booking_id, amount, reason, staff_id) ON refund TO finance_officer;
GRANT EXECUTE ON FUNCTION booking_total(integer) TO finance_officer;

-- ---------------------------------------------------------------------------
-- marketing_officer: promo codes (BR5) and sales trends.
-- ---------------------------------------------------------------------------
GRANT SELECT, INSERT, UPDATE, DELETE ON promo_code TO marketing_officer;
GRANT SELECT ON promo_redemption TO marketing_officer;
GRANT SELECT ON v_monthly_sales, v_seat_availability TO marketing_officer;
GRANT EXECUTE ON FUNCTION promo_uses_left(integer) TO marketing_officer;

-- ---------------------------------------------------------------------------
-- auditor: read only. Every table except the contract-term columns of
-- organizer (column privileges) and except audit_log (read through
-- v_audit_log, which hides the values of those columns).
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  t text;
BEGIN
  FOR t IN
    SELECT c.relname FROM pg_class c
    WHERE c.relnamespace = 'ticket'::regnamespace AND c.relkind IN ('r', 'v')
      AND c.relname NOT IN ('organizer', 'audit_log')
  LOOP
    EXECUTE format('GRANT SELECT ON %I TO auditor', t);
  END LOOP;
END
$$;
GRANT SELECT (organizer_id, name, kind, tax_no, email, phone, city, contract_start, contract_end)
  ON organizer TO auditor;
GRANT EXECUTE ON FUNCTION seat_map(integer), promo_uses_left(integer), booking_total(integer),
                          seat_label(integer)
  TO auditor;
