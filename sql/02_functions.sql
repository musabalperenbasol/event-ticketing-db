-- 02_functions.sql
-- Functions:   booking_total, seat_label, seat_map, promo_uses_left
-- Procedures:  hold_seats, confirm_booking, check_in_ticket, move_booking
--
-- The procedures use now() as the time of every change. A failing check
-- raises an exception that names the objects (booking, performance, seat,
-- staff codes) and the numbers involved; the CALL statement then fails as a
-- whole, so nothing the procedure already wrote stays behind (G1, shown in
-- sql/11_procedures_demo.sql). Seats are always locked in seat_id order, so
-- two procedures that touch the same seats cannot deadlock.

SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- booking_total(booking_id)  (BR9)
--
--   subtotal  = sum of the line prices (copied at booking time, BR4)
--   discount  = subtotal * promo discount %          (0 without a promo code)
--   fee       = 10.00 TRY service fee per ticket (= per line)
--   total     = (subtotal - discount + fee) * 1.20   (20 % VAT)
--
-- Each step is rounded to kuruş (2 decimals). A booking without lines costs
-- 0.00. Trigger 3 stores the result in booking.total_amount; this function is
-- the single place where the formula is written down.
-- ---------------------------------------------------------------------------
CREATE FUNCTION booking_total(p_booking_id integer)
RETURNS numeric(12,2)
LANGUAGE sql
STABLE
AS $$
  WITH l AS (
    SELECT coalesce(sum(bl.unit_price), 0)::numeric(12,2) AS subtotal,
           count(*)                                       AS tickets
    FROM booking_line bl
    WHERE bl.booking_id = p_booking_id
  ),
  d AS (
    SELECT round(l.subtotal * coalesce(pr.discount_pct, 0) / 100, 2) AS discount
    FROM l
    LEFT JOIN promo_redemption pr ON pr.booking_id = p_booking_id
  )
  SELECT round((l.subtotal - d.discount + 10.00 * l.tickets) * 1.20, 2)::numeric(12,2)
  FROM l, d;
$$;

COMMENT ON FUNCTION booking_total(integer) IS
  'BR9: (sum of line prices - promo discount + 10.00 TRY per ticket) + 20 % VAT, in TRY.';

-- ---------------------------------------------------------------------------
-- seat_label(seat_id): 'PAR A-3' (section, row, number) for messages.
-- ---------------------------------------------------------------------------
CREATE FUNCTION seat_label(p_seat_id integer)
RETURNS text
LANGUAGE sql
STABLE
AS $$
  SELECT coalesce((SELECT sc.section_code || ' ' || s.row_label || '-' || s.seat_number
                   FROM seat s JOIN section sc ON sc.section_id = s.section_id
                   WHERE s.seat_id = p_seat_id),
                  'unknown seat') || ' (seat ' || p_seat_id || ')';
$$;

-- ---------------------------------------------------------------------------
-- seat_map(performance_id)  (BR1, BR4)
--
-- One row per seat of the performance's hall: where it is, its category,
-- its current status and the current price of its category. The booking that
-- holds a seat is not shown (customers see the seat map too).
-- ---------------------------------------------------------------------------
CREATE FUNCTION seat_map(p_performance_id integer)
RETURNS TABLE (seat_id       integer,
               section_code  text,
               section_name  text,
               category_code text,
               row_label     text,
               seat_number   smallint,
               status        seat_status,
               price         numeric(12,2))
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM performance p WHERE p.performance_id = p_performance_id) THEN
    RAISE EXCEPTION 'performance % does not exist', p_performance_id
      USING ERRCODE = 'no_data_found';
  END IF;

  RETURN QUERY
  SELECT s.seat_id, sc.section_code, sc.name, sc.category_code,
         s.row_label, s.seat_number, ps.status, pl.price::numeric(12,2)
  FROM performance_seat ps
  JOIN seat s     ON s.seat_id = ps.seat_id
  JOIN section sc ON sc.section_id = s.section_id
  LEFT JOIN price_list pl ON pl.performance_id = ps.performance_id
                         AND pl.category_code = sc.category_code
  WHERE ps.performance_id = p_performance_id
  ORDER BY sc.section_code, length(s.row_label), s.row_label, s.seat_number;
END;
$$;

COMMENT ON FUNCTION seat_map(integer) IS
  'BR1: every seat of the performance with section, category, current status and price.';

-- ---------------------------------------------------------------------------
-- promo_uses_left(promo_code_id)  (BR5)
--
-- max_redemptions minus the redemption rows of the code (never below 0).
-- It counts uses only; whether the code is valid at a given time is checked
-- against valid_from / valid_to when it is redeemed (trigger 7).
-- ---------------------------------------------------------------------------
CREATE FUNCTION promo_uses_left(p_promo_code_id integer)
RETURNS integer
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_max   integer;
  v_used  integer;
BEGIN
  SELECT max_redemptions INTO v_max FROM promo_code WHERE promo_code_id = p_promo_code_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'promo code % does not exist', p_promo_code_id
      USING ERRCODE = 'no_data_found';
  END IF;
  SELECT count(*) INTO v_used FROM promo_redemption WHERE promo_code_id = p_promo_code_id;
  RETURN greatest(v_max - v_used, 0);
END;
$$;

COMMENT ON FUNCTION promo_uses_left(integer) IS
  'BR5: max_redemptions - number of redemptions of the code (at least 0).';

-- ---------------------------------------------------------------------------
-- check_seat_list(context, seat_ids): the common checks of a seat id list
-- (not empty, no NULL, no duplicates, every seat exists).
-- ---------------------------------------------------------------------------
CREATE FUNCTION check_seat_list(p_context text, p_seat_ids integer[])
RETURNS void
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_bad text;
BEGIN
  IF p_seat_ids IS NULL OR cardinality(p_seat_ids) = 0 THEN
    RAISE EXCEPTION '%: no seats given', p_context
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF array_position(p_seat_ids, NULL) IS NOT NULL THEN
    RAISE EXCEPTION '%: the seat list % contains an empty (NULL) seat id', p_context, p_seat_ids
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  SELECT string_agg(x::text, ', ' ORDER BY x) INTO v_bad
  FROM (SELECT x FROM unnest(p_seat_ids) x GROUP BY x HAVING count(*) > 1) d;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: seat id(s) % appear more than once in the seat list', p_context, v_bad
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  SELECT string_agg(x::text, ', ' ORDER BY x) INTO v_bad
  FROM unnest(p_seat_ids) x
  WHERE NOT EXISTS (SELECT 1 FROM seat s WHERE s.seat_id = x);
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: seat id(s) % do not exist', p_context, v_bad
      USING ERRCODE = 'foreign_key_violation';
  END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- take_seat(...): locks one seat of a performance, checks that it is
-- AVAILABLE and moves it to HELD or SOLD for the booking (a history row;
-- trigger 1 writes the current status and seats_remaining).
-- ---------------------------------------------------------------------------
CREATE FUNCTION take_seat(p_context text, p_performance_id integer, p_seat_id integer,
                          p_new_status seat_status, p_booking_id integer, p_reason text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_status  seat_status;
  v_code    text;
BEGIN
  SELECT ps.status INTO v_status
  FROM performance_seat ps
  WHERE ps.performance_id = p_performance_id AND ps.seat_id = p_seat_id
  FOR UPDATE;

  IF v_status IS DISTINCT FROM 'AVAILABLE' THEN
    SELECT performance_code INTO v_code FROM performance WHERE performance_id = p_performance_id;
    RAISE EXCEPTION '%: seat % of performance % is %, not AVAILABLE',
      p_context, seat_label(p_seat_id), v_code, coalesce(v_status::text, 'not on sale')
      USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO seat_status_history (performance_id, seat_id, old_status, new_status, booking_id, changed_at, reason)
  VALUES (p_performance_id, p_seat_id, 'AVAILABLE', p_new_status, p_booking_id, now(), p_reason);
END;
$$;

-- ---------------------------------------------------------------------------
-- hold_seats(booking_id, seat_ids)  (BR1, BR4, BR6)
--
-- Adds one ticket (booking line) per seat to a HELD booking and holds the
-- seats for it. Checks:
--   * the seat list is valid (not empty, no NULL, no duplicates, seats exist);
--   * the booking exists and is HELD, its 10-minute hold has not run out and
--     its performance has not started;
--   * every seat is in the hall of the performance, has a price for its
--     category and is not already in this booking; at most 50 tickets;
--   * every seat is AVAILABLE right now (checked under a row lock, so two
--     sessions can never hold the same seat).
-- The line price comes from the price list (trigger 3, BR4). All seats or
-- none: if one seat is not available, the seats already held by this call
-- are released again with the failing statement.
-- ---------------------------------------------------------------------------
CREATE PROCEDURE hold_seats(p_booking_id integer, p_seat_ids integer[])
LANGUAGE plpgsql
AS $$
DECLARE
  b        booking%ROWTYPE;
  p        performance%ROWTYPE;
  v_ctx    text;
  v_bad    text;
  v_lines  integer;
  v_seat   integer;
BEGIN
  SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'hold_seats: booking % does not exist', p_booking_id
      USING ERRCODE = 'no_data_found';
  END IF;
  v_ctx := 'hold_seats, booking ' || b.booking_code;

  PERFORM check_seat_list(v_ctx, p_seat_ids);

  IF b.status <> 'HELD' THEN
    RAISE EXCEPTION '%: the booking is %; seats can only be held for a HELD booking', v_ctx, b.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF now() > b.hold_started_at + interval '10 minutes' THEN
    RAISE EXCEPTION '%: the 10-minute hold started at % ran out at %; start a new booking',
      v_ctx, b.hold_started_at, b.hold_started_at + interval '10 minutes'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO p FROM performance WHERE performance_id = b.performance_id;
  IF now() >= p.starts_at THEN
    RAISE EXCEPTION '%: performance % started at %; no more seats can be held',
      v_ctx, p.performance_code, p.starts_at
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT string_agg(seat_label(x), ', ' ORDER BY x) INTO v_bad
  FROM unnest(p_seat_ids) x
  JOIN seat s     ON s.seat_id = x
  JOIN section sc ON sc.section_id = s.section_id
  WHERE sc.hall_id <> p.hall_id;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: seat(s) % are not in the hall of performance %', v_ctx, v_bad, p.performance_code
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT string_agg(seat_label(x), ', ' ORDER BY x) INTO v_bad
  FROM unnest(p_seat_ids) x
  JOIN seat s     ON s.seat_id = x
  JOIN section sc ON sc.section_id = s.section_id
  WHERE NOT EXISTS (SELECT 1 FROM price_list pl
                    WHERE pl.performance_id = p.performance_id AND pl.category_code = sc.category_code);
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: performance % has no price for the category of seat(s) %', v_ctx, p.performance_code, v_bad
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT string_agg(seat_label(bl.seat_id), ', ' ORDER BY bl.seat_id) INTO v_bad
  FROM booking_line bl
  WHERE bl.booking_id = b.booking_id AND bl.seat_id = ANY (p_seat_ids);
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: the booking already has seat(s) %', v_ctx, v_bad
      USING ERRCODE = 'unique_violation';
  END IF;

  SELECT count(*) INTO v_lines FROM booking_line WHERE booking_id = b.booking_id;
  IF v_lines + cardinality(p_seat_ids) > 50 THEN
    RAISE EXCEPTION '%: % + % tickets would be more than the 50 tickets a booking can have',
      v_ctx, v_lines, cardinality(p_seat_ids)
      USING ERRCODE = 'check_violation';
  END IF;

  -- One seat at a time, in seat_id order (fixed lock order).
  FOR v_seat IN SELECT x FROM unnest(p_seat_ids) x ORDER BY x LOOP
    INSERT INTO booking_line (booking_id, seat_id) VALUES (b.booking_id, v_seat);
    PERFORM take_seat(v_ctx, p.performance_id, v_seat, 'HELD', b.booking_id, 'seat held');
  END LOOP;
END;
$$;

COMMENT ON PROCEDURE hold_seats(integer, integer[]) IS
  'BR1/BR4/BR6: adds the seats to a HELD booking and holds them; all seats or none.';

-- ---------------------------------------------------------------------------
-- confirm_booking(booking_id)  (BR2, BR3, BR9)
--
-- Checks that the booking is HELD, has at least one ticket, was held at most
-- 10 minutes ago, that its performance has not started, that every seat of
-- it is HELD by this booking right now and that it is paid in full (payments
-- come before the confirmation, see data rule 3 in 08_checks.sql). Then it
-- sets CONFIRMED; trigger 2 turns every seat HELD -> SOLD.
-- ---------------------------------------------------------------------------
CREATE PROCEDURE confirm_booking(p_booking_id integer)
LANGUAGE plpgsql
AS $$
DECLARE
  b        booking%ROWTYPE;
  p        performance%ROWTYPE;
  v_ctx    text;
  v_lines  integer;
  v_paid   numeric(12,2);
  v_bad    text;
BEGIN
  SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'confirm_booking: booking % does not exist', p_booking_id
      USING ERRCODE = 'no_data_found';
  END IF;
  v_ctx := 'confirm_booking, booking ' || b.booking_code;

  IF b.status <> 'HELD' THEN
    RAISE EXCEPTION '%: the booking is %; only a HELD booking can be confirmed', v_ctx, b.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT count(*) INTO v_lines FROM booking_line WHERE booking_id = b.booking_id;
  IF v_lines = 0 THEN
    RAISE EXCEPTION '%: the booking has no tickets and cannot be confirmed', v_ctx
      USING ERRCODE = 'check_violation';
  END IF;

  IF now() > b.hold_started_at + interval '10 minutes' THEN
    RAISE EXCEPTION '%: the hold started at % and ran out at % (10 minutes); it can no longer be confirmed',
      v_ctx, b.hold_started_at, b.hold_started_at + interval '10 minutes'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO p FROM performance WHERE performance_id = b.performance_id;
  IF now() >= p.starts_at THEN
    RAISE EXCEPTION '%: performance % started at %', v_ctx, p.performance_code, p.starts_at
      USING ERRCODE = 'check_violation';
  END IF;

  -- Lock the seats of the booking (seat_id order), then check them.
  PERFORM 1
  FROM performance_seat ps
  WHERE ps.performance_id = p.performance_id
    AND ps.seat_id IN (SELECT seat_id FROM booking_line WHERE booking_id = b.booking_id)
  ORDER BY ps.seat_id
  FOR UPDATE;

  SELECT string_agg(seat_label(bl.seat_id) || ' is ' || coalesce(ps.status::text, 'not on sale')
                    || coalesce(' for booking ' || ob.booking_code, ''), ', ' ORDER BY bl.seat_id)
  INTO v_bad
  FROM booking_line bl
  LEFT JOIN performance_seat ps ON ps.performance_id = p.performance_id AND ps.seat_id = bl.seat_id
  LEFT JOIN booking ob ON ob.booking_id = ps.held_by_booking_id
  WHERE bl.booking_id = b.booking_id
    AND (ps.status IS DISTINCT FROM 'HELD' OR ps.held_by_booking_id IS DISTINCT FROM b.booking_id);
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: not every seat is HELD by this booking: %', v_ctx, v_bad
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT coalesce(sum(amount), 0) INTO v_paid FROM payment WHERE booking_id = b.booking_id;
  IF v_paid <> b.total_amount THEN
    RAISE EXCEPTION '%: % TRY of % TRY is paid; a booking is confirmed only when it is paid in full',
      v_ctx, v_paid, b.total_amount
      USING ERRCODE = 'check_violation';
  END IF;

  UPDATE booking SET status = 'CONFIRMED', confirmed_at = now()
  WHERE booking_id = b.booking_id;
END;
$$;

COMMENT ON PROCEDURE confirm_booking(integer) IS
  'BR2/BR3: confirms a paid HELD booking within 10 minutes; its seats become SOLD.';

-- ---------------------------------------------------------------------------
-- check_in_ticket(booking_id, line_no, gate [, door_staff_id])  (BR3)
--
-- Records that the ticket (booking line) was used at a gate. Checks:
--   * the booking is CONFIRMED or CHECKED_IN and has this line;
--   * the door staff member is DOOR_STAFF at the venue of the performance.
--     Without door_staff_id, the staff member linked to the login
--     (staff.db_user = app_user(), the login or the role set by SET ROLE) is used;
--   * the gate looks like G1, G2, ...;
--   * doors open 3 hours before the start; no check-in after the end;
--   * a ticket is checked in at most once: the check_in primary key decides,
--     even for two gates at the same moment; the nested block turns its
--     unique_violation into a message naming the first check-in.
-- The first check-in of a CONFIRMED booking moves it to CHECKED_IN.
-- ---------------------------------------------------------------------------
CREATE PROCEDURE check_in_ticket(p_booking_id integer, p_line_no integer, p_gate text,
                                 p_door_staff_id integer DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
  b        booking%ROWTYPE;
  p        performance%ROWTYPE;
  st       staff%ROWTYPE;
  first    check_in%ROWTYPE;
  v_ctx    text;
  v_seat   integer;
  v_venue  integer;
BEGIN
  SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'check_in_ticket: booking % does not exist', p_booking_id
      USING ERRCODE = 'no_data_found';
  END IF;
  v_ctx := format('check_in_ticket, booking %s line %s', b.booking_code, p_line_no);

  IF b.status NOT IN ('CONFIRMED', 'CHECKED_IN') THEN
    RAISE EXCEPTION '%: the booking is %; only CONFIRMED or CHECKED_IN bookings can be checked in', v_ctx, b.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT seat_id INTO v_seat FROM booking_line WHERE booking_id = b.booking_id AND line_no = p_line_no;
  IF NOT FOUND THEN
    RAISE EXCEPTION '%: the booking has no line % (it has % tickets)',
      v_ctx, p_line_no, (SELECT count(*) FROM booking_line WHERE booking_id = b.booking_id)
      USING ERRCODE = 'no_data_found';
  END IF;

  SELECT * INTO p FROM performance WHERE performance_id = b.performance_id;
  SELECT venue_id INTO v_venue FROM hall WHERE hall_id = p.hall_id;

  IF p_door_staff_id IS NULL THEN
    SELECT * INTO st FROM staff WHERE db_user = app_user();
    IF NOT FOUND THEN
      RAISE EXCEPTION '%: no door staff given, and login % is not linked to a staff member (staff.db_user)',
        v_ctx, app_user()
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
  ELSE
    SELECT * INTO st FROM staff WHERE staff_id = p_door_staff_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION '%: staff member % does not exist', v_ctx, p_door_staff_id
        USING ERRCODE = 'no_data_found';
    END IF;
  END IF;
  IF st.job <> 'DOOR_STAFF' THEN
    RAISE EXCEPTION '%: staff member % is %, not DOOR_STAFF', v_ctx, st.staff_no, st.job
      USING ERRCODE = 'check_violation';
  END IF;
  IF st.venue_id IS DISTINCT FROM v_venue THEN
    RAISE EXCEPTION '%: door staff % works at venue %, but performance % is at venue %', v_ctx, st.staff_no,
      coalesce((SELECT venue_code FROM venue WHERE venue_id = st.venue_id), 'head office'),
      p.performance_code, (SELECT venue_code FROM venue WHERE venue_id = v_venue)
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_gate IS NULL OR p_gate !~ '^G[0-9]{1,2}$' THEN
    RAISE EXCEPTION '%: gate "%" is not valid (G1, G2, ...)', v_ctx, p_gate
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  IF now() < p.starts_at - interval '3 hours' THEN
    RAISE EXCEPTION '%: performance % starts at %; doors open 3 hours before, at %',
      v_ctx, p.performance_code, p.starts_at, p.starts_at - interval '3 hours'
      USING ERRCODE = 'check_violation';
  END IF;
  IF now() >= p.ends_at THEN
    RAISE EXCEPTION '%: performance % ended at %; tickets can no longer be checked in',
      v_ctx, p.performance_code, p.ends_at
      USING ERRCODE = 'check_violation';
  END IF;

  -- Nested block = savepoint: only the failed INSERT is undone, then the
  -- error is raised again with the details of the first check-in.
  BEGIN
    INSERT INTO check_in (booking_id, line_no, door_staff_id, gate, checked_in_at)
    VALUES (b.booking_id, p_line_no, st.staff_id, p_gate, now());
  EXCEPTION WHEN unique_violation THEN
    SELECT * INTO first FROM check_in WHERE booking_id = b.booking_id AND line_no = p_line_no;
    RAISE EXCEPTION '%: ticket for seat % was already checked in at gate % at % by %',
      v_ctx, seat_label(v_seat), first.gate, first.checked_in_at,
      (SELECT staff_no FROM staff WHERE staff_id = first.door_staff_id)
      USING ERRCODE = 'unique_violation';
  END;

  IF b.status = 'CONFIRMED' THEN
    UPDATE booking SET status = 'CHECKED_IN' WHERE booking_id = b.booking_id;
  END IF;
END;
$$;

COMMENT ON PROCEDURE check_in_ticket(integer, integer, text, integer) IS
  'BR3: checks in one ticket once, at the venue of the performance; the first check-in sets CHECKED_IN.';

-- ---------------------------------------------------------------------------
-- move_booking(booking_id, new_performance_id, new_seat_ids)  (BR7, BR4)
--
-- Moves a CONFIRMED booking to another performance of the same event. The
-- i-th new seat replaces the seat of the i-th line (in line_no order). Checks:
--   * the booking is CONFIRMED; the new performance exists, is another
--     performance of the same event, and neither performance has started;
--   * one valid new seat per ticket, each in the hall of the new performance
--     and of the same ticket category as the seat it replaces;
--   * every new seat is AVAILABLE (under a row lock).
-- Steps: old seats SOLD -> AVAILABLE, booking -> new performance, new seats
-- AVAILABLE -> SOLD, lines get the new seats. The line prices stay as they
-- were booked (BR4, trigger 3), so total and payments do not change.
-- All or nothing: if a new seat turns out to be taken after the old seats
-- were already released, the whole CALL fails and the old seats stay sold.
-- ---------------------------------------------------------------------------
CREATE PROCEDURE move_booking(p_booking_id integer, p_new_performance_id integer, p_new_seat_ids integer[])
LANGUAGE plpgsql
AS $$
DECLARE
  b        booking%ROWTYPE;
  p_old    performance%ROWTYPE;
  p_new    performance%ROWTYPE;
  v_ctx    text;
  v_lines  integer;
  v_bad    text;
  v_seat   integer;
  v_line_nos   smallint[];
  v_old_seats  integer[];
BEGIN
  SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'move_booking: booking % does not exist', p_booking_id
      USING ERRCODE = 'no_data_found';
  END IF;
  v_ctx := 'move_booking, booking ' || b.booking_code;

  IF b.status <> 'CONFIRMED' THEN
    RAISE EXCEPTION '%: the booking is %; only a CONFIRMED booking can be moved', v_ctx, b.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO p_old FROM performance WHERE performance_id = b.performance_id;
  SELECT * INTO p_new FROM performance WHERE performance_id = p_new_performance_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION '%: performance % does not exist', v_ctx, p_new_performance_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF p_new.performance_id = p_old.performance_id THEN
    RAISE EXCEPTION '%: the booking is already for performance %', v_ctx, p_old.performance_code
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_new.event_id <> p_old.event_id THEN
    RAISE EXCEPTION '%: performance % is of event %, but the booking is for event %; a booking moves only within its event',
      v_ctx, p_new.performance_code,
      (SELECT event_code FROM event WHERE event_id = p_new.event_id),
      (SELECT event_code FROM event WHERE event_id = p_old.event_id)
      USING ERRCODE = 'check_violation';
  END IF;
  IF now() >= p_old.starts_at THEN
    RAISE EXCEPTION '%: its performance % started at %; it can no longer be moved', v_ctx, p_old.performance_code, p_old.starts_at
      USING ERRCODE = 'check_violation';
  END IF;
  IF now() >= p_new.starts_at THEN
    RAISE EXCEPTION '%: performance % started at %', v_ctx, p_new.performance_code, p_new.starts_at
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM check_seat_list(v_ctx, p_new_seat_ids);

  SELECT count(*) INTO v_lines FROM booking_line WHERE booking_id = b.booking_id;
  IF cardinality(p_new_seat_ids) <> v_lines THEN
    RAISE EXCEPTION '%: the booking has % tickets, but % new seats were given', v_ctx, v_lines, cardinality(p_new_seat_ids)
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  -- Line i (in line_no order) gets new seat i: the three arrays below are
  -- unnested side by side as mp(line_no, old_seat, new_seat).
  SELECT array_agg(line_no ORDER BY line_no), array_agg(seat_id ORDER BY line_no)
  INTO v_line_nos, v_old_seats
  FROM booking_line WHERE booking_id = b.booking_id;

  SELECT string_agg(seat_label(mp.new_seat), ', ' ORDER BY mp.line_no) INTO v_bad
  FROM unnest(v_line_nos, v_old_seats, p_new_seat_ids) AS mp(line_no, old_seat, new_seat)
  JOIN seat s     ON s.seat_id = mp.new_seat
  JOIN section sc ON sc.section_id = s.section_id
  WHERE sc.hall_id <> p_new.hall_id;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: seat(s) % are not in the hall of performance %', v_ctx, v_bad, p_new.performance_code
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT string_agg(format('line %s: old seat %s is %s, new seat %s is %s', mp.line_no,
                           seat_label(mp.old_seat), osc.category_code, seat_label(mp.new_seat), nsc.category_code),
                    '; ' ORDER BY mp.line_no)
  INTO v_bad
  FROM unnest(v_line_nos, v_old_seats, p_new_seat_ids) AS mp(line_no, old_seat, new_seat)
  JOIN seat os     ON os.seat_id = mp.old_seat
  JOIN section osc ON osc.section_id = os.section_id
  JOIN seat ns     ON ns.seat_id = mp.new_seat
  JOIN section nsc ON nsc.section_id = ns.section_id
  WHERE osc.category_code <> nsc.category_code;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: each new seat must be of the same category as the seat it replaces (%)', v_ctx, v_bad
      USING ERRCODE = 'check_violation';
  END IF;

  -- 1. Release the old seats (trigger 1 checks they are SOLD by this booking).
  INSERT INTO seat_status_history (performance_id, seat_id, old_status, new_status, booking_id, changed_at, reason)
  SELECT p_old.performance_id, mp.old_seat, 'SOLD', 'AVAILABLE', b.booking_id, now(),
         'booking moved to ' || p_new.performance_code
  FROM unnest(v_line_nos, v_old_seats, p_new_seat_ids) AS mp(line_no, old_seat, new_seat)
  ORDER BY mp.old_seat;

  -- 2. The booking now belongs to the new performance.
  UPDATE booking SET performance_id = p_new.performance_id WHERE booking_id = b.booking_id;

  -- 3. Sell the new seats, one at a time in seat_id order.
  FOR v_seat IN SELECT x FROM unnest(p_new_seat_ids) x ORDER BY x LOOP
    PERFORM take_seat(v_ctx, p_new.performance_id, v_seat, 'SOLD', b.booking_id,
                      'booking moved from ' || p_old.performance_code);
  END LOOP;

  -- 4. The lines get the new seats (one statement, so two lines may swap
  --    seats); unit_price stays as booked (trigger 3, BR4).
  UPDATE booking_line bl
  SET seat_id = mp.new_seat
  FROM unnest(v_line_nos, v_old_seats, p_new_seat_ids) AS mp(line_no, old_seat, new_seat)
  WHERE bl.booking_id = b.booking_id AND bl.line_no = mp.line_no AND bl.seat_id <> mp.new_seat;
END;
$$;

COMMENT ON PROCEDURE move_booking(integer, integer, integer[]) IS
  'BR7: moves a CONFIRMED booking to another performance of the same event, seat by seat of the same category; all or nothing.';
