-- 21_security_tests.sql
-- Tests of the roles and privileges of sql/05_security.sql. For every group
-- role, actions it must be allowed to do and actions it must be denied, each
-- run with SET ROLE; then the same through the two login users, which get
-- their privileges only from their group role. At the end, a privilege
-- matrix (tables x roles) read from the catalog, for the report.
--
-- One transaction, rolled back at the end (the data stays as it was); the
-- build runs it after sql/20_tests.sql:
--     psql -d ticketing -f sql/21_security_tests.sql
-- A test that does not hold raises an error and stops the script.
--
-- Helpers (created in the transaction and rolled back with it):
--   s_allow(role, action, sql)   PASS if sql runs as role without error
--   s_deny(role, action, sql)    PASS if sql fails as role with
--                                "permission denied" (insufficient_privilege)
--   s_state(role, action, cond)  PASS if the condition is true afterwards
-- The SQL of each test runs in a nested block with SET LOCAL ROLE; RESET ROLE
-- afterwards, so the next test starts as the build user again.

SET search_path = ticket;
\set VERBOSITY terse

BEGIN;

CREATE TEMP TABLE s_result (
  n        serial PRIMARY KEY,
  role     text NOT NULL,
  kind     text NOT NULL,          -- allowed | denied | state
  action   text NOT NULL,
  outcome  text NOT NULL,
  detail   text
) ON COMMIT DROP;

CREATE FUNCTION s_allow(p_role text, p_action text, p_sql text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_msg  text;
BEGIN
  BEGIN
    EXECUTE format('SET LOCAL ROLE %I', p_role);
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
  END;
  RESET ROLE;
  IF v_msg IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL [%] %: must be allowed, but failed with "%"', p_role, p_action, v_msg;
  END IF;
  INSERT INTO s_result (role, kind, action, outcome, detail) VALUES (p_role, 'allowed', p_action, 'PASS', 'done');
END;
$$;

CREATE FUNCTION s_deny(p_role text, p_action text, p_sql text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_msg    text;
  v_state  text;
BEGIN
  BEGIN
    EXECUTE format('SET LOCAL ROLE %I', p_role);
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_state = RETURNED_SQLSTATE;
  END;
  RESET ROLE;
  IF v_msg IS NULL THEN
    RAISE EXCEPTION 'FAIL [%] %: must be denied, but it was allowed', p_role, p_action;
  ELSIF v_state <> '42501' THEN             -- insufficient_privilege
    RAISE EXCEPTION 'FAIL [%] %: must be denied by a privilege, but failed with "%" (%)', p_role, p_action, v_msg, v_state;
  END IF;
  INSERT INTO s_result (role, kind, action, outcome, detail) VALUES (p_role, 'denied', p_action, 'PASS', v_msg);
END;
$$;

CREATE FUNCTION s_state(p_role text, p_action text, p_condition text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_ok  boolean;
BEGIN
  EXECUTE 'SELECT (' || p_condition || ')' INTO v_ok;
  IF v_ok IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL [%] %: condition is %: %', p_role, p_action, coalesce(v_ok::text, 'NULL'), p_condition;
  END IF;
  INSERT INTO s_result (role, kind, action, outcome, detail) VALUES (p_role, 'state', p_action, 'PASS', p_condition);
END;
$$;

-- ---------------------------------------------------------------------------
-- Set-up (as the build user): performance P-990201 of E-029 in ESK01-H2,
-- starting in 2 hours (doors are open), with price list and seat map.
-- ---------------------------------------------------------------------------
INSERT INTO performance (performance_code, event_id, hall_id, starts_at, ends_at)
SELECT 'P-990201', e.event_id, h.hall_id, date_trunc('minute', now()) + interval '2 hours',
       date_trunc('minute', now()) + interval '2 hours' + make_interval(mins => e.duration_min)
FROM event e, hall h
WHERE e.event_code = 'E-029' AND h.hall_code = 'ESK01-H2';

INSERT INTO price_list (performance_id, category_code, price)
SELECT p.performance_id, c.category_code, c.price
FROM performance p, (VALUES ('VIP', 900.00), ('CAT1', 600.00), ('CAT2', 400.00)) c(category_code, price)
WHERE p.performance_code = 'P-990201';

INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, reason)
SELECT p.performance_id, s.seat_id, 'AVAILABLE', now() - interval '1 day', 'sales opened'
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id
JOIN seat s ON s.section_id = sc.section_id
WHERE p.performance_code = 'P-990201'
ORDER BY s.seat_id;

SELECT
  (SELECT performance_id FROM performance WHERE performance_code = 'P-990201') AS p1,
  (SELECT staff_id FROM staff WHERE staff_no = 'S-033') AS clerk,
  (SELECT staff_id FROM staff WHERE staff_no = 'S-002') AS finance_staff,
  -- a cancelled booking of the sample data with money still to refund
  (SELECT min(b.booking_id) FROM booking b
   WHERE b.status = 'CANCELLED'
     AND (SELECT coalesce(sum(amount), 0) FROM payment p WHERE p.booking_id = b.booking_id)
       - (SELECT coalesce(sum(amount), 0) FROM refund r WHERE r.booking_id = b.booking_id) >= 1) AS refundable
\gset

SELECT
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 1) AS a1,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 2) AS a2,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'A' AND s.seat_number = 3) AS a3,
  max(s.seat_id) FILTER (WHERE sc.section_code = 'PAR' AND s.row_label = 'C' AND s.seat_number = 9) AS c9
FROM seat s
JOIN section sc ON sc.section_id = s.section_id
JOIN hall h ON h.hall_id = sc.hall_id
WHERE h.hall_code = 'ESK01-H2'
\gset

\o /dev/null

-- ===========================================================================
-- ticket_admin
-- ===========================================================================
SELECT s_allow('ticket_admin', 'rename a venue',
  $q$UPDATE venue SET name = name || ' ' WHERE venue_code = 'ESK-01'$q$);
SELECT s_allow('ticket_admin', 'read the contract terms (BR12)',
  'SELECT commission_rate, contract_fee FROM organizer');
SELECT s_deny('ticket_admin', 'rewrite the seat history (insert-only, BR6)',
  $q$UPDATE seat_status_history SET reason = 'changed' WHERE history_id = 1$q$);
SELECT s_deny('ticket_admin', 'delete the audit log (BR11)',
  'DELETE FROM audit_log');

-- ===========================================================================
-- box_office_clerk: a box-office sale, end to end
-- ===========================================================================
SELECT s_allow('box_office_clerk', 'register a walk-in customer',
  $q$INSERT INTO customer (first_name, last_name, email, city)
     VALUES ('Deniz', 'Test', 'deniz.test990@example.com', 'Eskişehir')$q$);
SELECT s_allow('box_office_clerk', 'create booking B-990201 at the box office',
  format($q$INSERT INTO booking (booking_code, customer_id, performance_id, channel, clerk_id)
            SELECT 'B-990201', customer_id, %s, 'BOX_OFFICE', %s FROM customer
            WHERE email = 'deniz.test990@example.com'$q$, :p1, :clerk));
SELECT booking_id AS bk FROM booking WHERE booking_code = 'B-990201' \gset
SELECT s_allow('box_office_clerk', 'see the seat map (seat_map)',
  format('SELECT * FROM seat_map(%s)', :p1));
SELECT s_allow('box_office_clerk', 'hold PAR A-1, A-2 with hold_seats',
  format('CALL hold_seats(%s, ARRAY[%s, %s])', :bk, :a1, :a2));
SELECT s_allow('box_office_clerk', 'take a cash payment of the total',
  format($q$INSERT INTO payment (booking_id, amount, method, clerk_id)
            SELECT booking_id, total_amount, 'CASH', %s FROM booking WHERE booking_code = 'B-990201'$q$, :clerk));
SELECT s_allow('box_office_clerk', 'confirm the booking with confirm_booking',
  format('CALL confirm_booking(%s)', :bk));
SELECT s_deny('box_office_clerk', 'write a seat status directly (only through the procedures)',
  format($q$INSERT INTO seat_status_history (performance_id, seat_id, new_status) VALUES (%s, %s, 'BLOCKED')$q$, :p1, :a3));
SELECT s_deny('box_office_clerk', 'call the helper take_seat, which skips the checks',
  format($q$SELECT take_seat('x', %s, %s, 'SOLD', NULL, 'x')$q$, :p1, :a3));
SELECT s_deny('box_office_clerk', 'set a booking total by hand',
  $q$UPDATE booking SET total_amount = 1 WHERE booking_code = 'B-990201'$q$);
SELECT s_deny('box_office_clerk', 'check a ticket in (door staff only)',
  format($q$CALL check_in_ticket(%s, 1, 'G1')$q$, :bk));
SELECT s_deny('box_office_clerk', 'read the contract terms (BR12)',
  'SELECT commission_rate FROM organizer');
SELECT s_deny('box_office_clerk', 'record a refund (finance only)',
  format($q$INSERT INTO refund (booking_id, amount, reason) VALUES (%s, 1.00, 'test')$q$, :refundable));
SELECT s_state('box_office_clerk', 'the seat history of the sale names the role, not the function owner',
  format($q$(SELECT array_agg(DISTINCT changed_by) FROM seat_status_history
            WHERE performance_id = %s AND seat_id IN (%s, %s) AND booking_id IS NOT NULL) = ARRAY['box_office_clerk']$q$,
         :p1, :a1, :a2));

-- ===========================================================================
-- door_staff
-- ===========================================================================
SELECT s_allow('door_staff', 'see who is booked for P-990201 (names and seats)',
  format($q$SELECT b.booking_code, c.first_name, c.last_name, seat_label(bl.seat_id)
            FROM booking b JOIN customer c USING (customer_id) JOIN booking_line bl USING (booking_id)
            WHERE b.performance_id = %s$q$, :p1));
SELECT s_deny('door_staff', 'read the e-mail addresses of customers',
  'SELECT email FROM customer');
SELECT s_deny('door_staff', 'hold seats (box office only)',
  format('CALL hold_seats(%s, ARRAY[%s])', :bk, :a3));
SELECT s_deny('door_staff', 'insert a check-in row directly (only check_in_ticket)',
  $q$INSERT INTO check_in (booking_id, line_no, door_staff_id, gate)
     SELECT booking_id, 2, 1, 'G1' FROM booking WHERE booking_code = 'B-990201'$q$);

-- ===========================================================================
-- event_planner
-- ===========================================================================
SELECT s_allow('event_planner', 'change the CAT2 price of P-990201',
  format($q$UPDATE price_list SET price = 450.00 WHERE performance_id = %s AND category_code = 'CAT2'$q$, :p1));
SELECT s_allow('event_planner', 'block seat PAR C-9 of P-990201',
  format($q$INSERT INTO seat_status_history (performance_id, seat_id, new_status, reason)
            VALUES (%s, %s, 'BLOCKED', 'camera position')$q$, :p1, :c9));
SELECT s_state('event_planner', 'the price change is in the audit log as event_planner (BR11)',
  format($q$EXISTS (SELECT 1 FROM audit_log WHERE table_name = 'price_list' AND changed_by = 'event_planner'
                    AND row_key = jsonb_build_object('performance_id', %s, 'category_code', 'CAT2'))$q$, :p1));
SELECT s_deny('event_planner', 'hold a seat for a booking through the history (booking_id column)',
  format($q$INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id)
            SELECT %s, %s, 'HELD', booking_id FROM booking WHERE booking_code = 'B-990201'$q$, :p1, :a3));
SELECT s_deny('event_planner', 'set seats_remaining by hand',
  format('UPDATE performance SET seats_remaining = 0 WHERE performance_id = %s', :p1));
SELECT s_deny('event_planner', 'read payments',
  'SELECT * FROM payment');
SELECT s_deny('event_planner', 'read the contract terms (BR12)',
  'SELECT contract_fee FROM organizer');

-- ===========================================================================
-- finance_officer
-- ===========================================================================
SELECT s_allow('finance_officer', 'read the contract terms (BR12)',
  'SELECT name, commission_rate, contract_fee FROM organizer');
SELECT s_allow('finance_officer', 'read booking balances and the full audit log',
  'SELECT * FROM v_booking_balance; SELECT * FROM audit_log');
SELECT s_allow('finance_officer', 'refund 1.00 TRY of a cancelled booking',
  format($q$INSERT INTO refund (booking_id, amount, reason, staff_id) VALUES (%s, 1.00, 'test', %s)$q$,
         :refundable, :finance_staff));
SELECT s_deny('finance_officer', 'change a payment',
  'UPDATE payment SET amount = amount WHERE payment_id = 1');
SELECT s_deny('finance_officer', 'change a contract term (administrator only)',
  'UPDATE organizer SET commission_rate = 0 WHERE organizer_id = 1');
SELECT s_deny('finance_officer', 'create a promo code',
  $q$INSERT INTO promo_code (code, description, discount_pct, valid_from, valid_to, max_redemptions)
     VALUES ('FIN990', 'x', 5, now(), now() + interval '1 day', 1)$q$);

-- ===========================================================================
-- marketing_officer
-- ===========================================================================
SELECT s_allow('marketing_officer', 'create promo code MKT990',
  $q$INSERT INTO promo_code (code, description, discount_pct, valid_from, valid_to, max_redemptions)
     VALUES ('MKT990', 'spring test', 15, now(), now() + interval '30 days', 50)$q$);
SELECT s_allow('marketing_officer', 'read monthly sales and promo uses',
  $q$SELECT * FROM v_monthly_sales; SELECT code, promo_uses_left(promo_code_id) FROM promo_code$q$);
SELECT s_deny('marketing_officer', 'read customers',
  'SELECT * FROM customer');
SELECT s_deny('marketing_officer', 'read the contract terms (BR12)',
  'SELECT commission_rate FROM organizer');

-- ===========================================================================
-- auditor
-- ===========================================================================
SELECT s_allow('auditor', 'read bookings, payments and the seat history',
  'SELECT count(*) FROM booking; SELECT count(*) FROM payment; SELECT count(*) FROM seat_status_history');
SELECT s_allow('auditor', 'read organizers without the contract terms (column privileges)',
  'SELECT name, contract_start, contract_end FROM organizer');
SELECT s_allow('auditor', 'read the audit log through v_audit_log',
  'SELECT * FROM v_audit_log');
SELECT s_deny('auditor', 'read the contract fee (BR12)',
  'SELECT contract_fee FROM organizer');
SELECT s_deny('auditor', 'read the audit log table (it holds contract-term values)',
  'SELECT * FROM audit_log');
SELECT s_deny('auditor', 'change a booking (read only)',
  $q$UPDATE booking SET channel = channel WHERE booking_code = 'B-990201'$q$);

-- ===========================================================================
-- login users: privileges only through their group role
-- ===========================================================================
SELECT s_allow('demo_door', 'check in line 1 of B-990201 at G2, without naming the door staff',
  format($q$CALL check_in_ticket(%s, 1, 'G2')$q$, :bk));
SELECT s_state('demo_door', 'the check-in is recorded for staff S-034 (staff.db_user = demo_door)',
  $q$(SELECT st.staff_no FROM check_in ci JOIN booking b USING (booking_id) JOIN staff st ON st.staff_id = ci.door_staff_id
      WHERE b.booking_code = 'B-990201' AND ci.line_no = 1) = 'S-034'$q$);
SELECT s_deny('demo_door', 'read payments',
  'SELECT * FROM payment');
SELECT s_allow('demo_box_office', 'see the seat map',
  format('SELECT * FROM seat_map(%s)', :p1));
SELECT s_deny('demo_box_office', 'read the contract terms (BR12)',
  'SELECT commission_rate FROM organizer');

\o

-- ---------------------------------------------------------------------------
-- Results
-- ---------------------------------------------------------------------------
\echo '== Security tests (SET ROLE)'
SELECT n, role, kind, action, outcome FROM s_result ORDER BY n;

\echo '-- the message each denied action got'
SELECT n, role, detail AS denied_with FROM s_result WHERE kind = 'denied' ORDER BY n;

SELECT count(DISTINCT role) FILTER (WHERE kind = 'allowed') = 9
   AND count(DISTINCT role) FILTER (WHERE kind = 'denied') = 9
   AND bool_and(outcome = 'PASS') AS ok,
   count(*) AS tests
FROM s_result \gset
\if :ok
\echo 'ALL' :tests 'SECURITY TESTS PASS (each of the 7 roles and 2 login users: allowed and denied actions)'
\else
DO $$ BEGIN RAISE EXCEPTION '21_security_tests: a role has no allowed or no denied test'; END $$;
\endif

-- ---------------------------------------------------------------------------
-- Privilege matrix from the catalog: S = SELECT, I = INSERT, U = UPDATE,
-- D = DELETE on the whole table; lower case = only on some columns.
-- ---------------------------------------------------------------------------
\echo '== Privilege matrix (S I U D; lower case = some columns only)'
WITH cell AS (
  SELECT c.relkind, c.relname, r.role,
         string_agg(CASE WHEN has_table_privilege(r.role, c.oid, x.priv) THEN upper(x.letter)
                         WHEN x.priv <> 'DELETE' AND has_any_column_privilege(r.role, c.oid, x.priv) THEN x.letter
                         ELSE '-' END, '' ORDER BY x.ord) AS privs
  FROM pg_class c
  CROSS JOIN (VALUES ('ticket_admin'), ('box_office_clerk'), ('door_staff'), ('event_planner'),
                     ('finance_officer'), ('marketing_officer'), ('auditor')) r(role)
  CROSS JOIN (VALUES (1, 'SELECT', 's'), (2, 'INSERT', 'i'), (3, 'UPDATE', 'u'), (4, 'DELETE', 'd')) x(ord, priv, letter)
  WHERE c.relnamespace = 'ticket'::regnamespace AND c.relkind IN ('r', 'v')
  GROUP BY c.relkind, c.relname, r.role
)
SELECT relname AS "table",
       max(privs) FILTER (WHERE role = 'ticket_admin')      AS admin,
       max(privs) FILTER (WHERE role = 'box_office_clerk')  AS clerk,
       max(privs) FILTER (WHERE role = 'door_staff')        AS door,
       max(privs) FILTER (WHERE role = 'event_planner')     AS planner,
       max(privs) FILTER (WHERE role = 'finance_officer')   AS finance,
       max(privs) FILTER (WHERE role = 'marketing_officer') AS marketing,
       max(privs) FILTER (WHERE role = 'auditor')           AS auditor
FROM cell
GROUP BY relkind, relname
ORDER BY relkind, relname;

ROLLBACK;
