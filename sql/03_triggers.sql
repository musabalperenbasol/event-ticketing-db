-- 03_triggers.sql
-- Triggers that keep the stored state consistent:
--   trigger 1  seat_status_history -> performance_seat + performance.seats_remaining (BR1, BR6)
--   trigger 2  booking status transitions, confirmation checks, seat release (BR2, BR3)
--   trigger 3  booking_line price from the price list + booking total (BR4, BR9)
--   trigger 4  audit of price-list prices and organizer contract terms (BR11)
--   guards     the derived columns (current seat status, seats_remaining,
--              total_amount) can only be changed by these triggers
--
-- The seed (06_seed.sql) runs after this file, so all sample data goes
-- through these rules.

SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- Guard: derived columns are written only from inside another trigger.
-- pg_trigger_depth() is 1 when the guard itself is the outermost trigger,
-- i.e. when a user statement (or a procedure) changes the column directly.
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_derived_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF pg_trigger_depth() < 2 THEN
    RAISE EXCEPTION '%.% is derived data and cannot be changed directly (%)',
      TG_TABLE_NAME, TG_ARGV[0], TG_ARGV[1]
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;
  RETURN NEW;
END;
$$;

-- Current seat status: only trigger 1 writes it (insert a history row instead).
CREATE TRIGGER performance_seat_guard
  BEFORE INSERT OR UPDATE ON performance_seat
  FOR EACH ROW EXECUTE FUNCTION trg_derived_guard('status', 'insert a seat_status_history row');

-- seats_remaining: only trigger 1 writes it.
CREATE TRIGGER performance_seats_remaining_guard
  BEFORE UPDATE OF seats_remaining ON performance
  FOR EACH ROW EXECUTE FUNCTION trg_derived_guard('seats_remaining', 'maintained from seat_status_history');

-- total_amount: only trigger 3 writes it.
CREATE TRIGGER booking_total_guard
  BEFORE UPDATE OF total_amount ON booking
  FOR EACH ROW EXECUTE FUNCTION trg_derived_guard('total_amount', 'maintained from booking lines and promo code');

-- A new performance starts with no seats; its seat map is opened by inserting
-- one creation row per seat into seat_status_history. Its hall cannot change
-- once the seat map exists, because the seat rows belong to the old hall.
CREATE FUNCTION trg_performance_check()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.seats_remaining := 0;
  ELSIF NEW.hall_id <> OLD.hall_id
        AND EXISTS (SELECT 1 FROM performance_seat WHERE performance_id = OLD.performance_id) THEN
    RAISE EXCEPTION 'performance % already has a seat map for hall %; its hall cannot change',
      OLD.performance_code, OLD.hall_id
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER performance_check
  BEFORE INSERT OR UPDATE OF hall_id ON performance
  FOR EACH ROW EXECUTE FUNCTION trg_performance_check();

-- ---------------------------------------------------------------------------
-- Trigger 1: seat status change (BR1, BR6)
--
-- Every change of a seat's status is an INSERT into seat_status_history. This
-- BEFORE INSERT trigger
--   * locks the seat's current-status row (FOR UPDATE), so two sessions cannot
--     both move the same seat from AVAILABLE;
--   * fills old_status from the current row (a caller may leave it NULL) and
--     rejects the row if the caller's old_status is out of date;
--   * accepts only the legal transitions below;
--   * writes the new current status, its holder and time into performance_seat
--     and moves performance.seats_remaining by +1 / -1.
--
-- Legal transitions (anything else raises an error):
--   (none)    -> AVAILABLE   creation: opens the seat for the performance;
--                             the seat must be in the performance's hall
--   AVAILABLE -> HELD        booking must be HELD
--   AVAILABLE -> SOLD        booking must be CONFIRMED (move to a new seat, BR7)
--   AVAILABLE -> BLOCKED     no booking
--   HELD      -> SOLD        same booking that holds the seat (confirmation)
--   HELD      -> AVAILABLE   release by the holding booking (expiry, cancel)
--   SOLD      -> AVAILABLE   release by the holding booking (cancel, move)
--   BLOCKED   -> AVAILABLE   no booking
-- A change can never be dated before the current status (status_since).
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_seat_status_change()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  cur         performance_seat%ROWTYPE;
  b_status    booking_status;
  b_perf      integer;
  transition  text;
BEGIN
  SELECT * INTO cur
  FROM performance_seat
  WHERE performance_id = NEW.performance_id AND seat_id = NEW.seat_id
  FOR UPDATE;

  -- Creation of the seat for this performance.
  IF NOT FOUND THEN
    IF NEW.old_status IS NOT NULL OR NEW.new_status <> 'AVAILABLE' OR NEW.booking_id IS NOT NULL THEN
      RAISE EXCEPTION 'seat % has no status yet for performance %; its first history row must be (none) -> AVAILABLE without a booking',
        NEW.seat_id, NEW.performance_id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT EXISTS (SELECT 1
                   FROM seat s
                   JOIN section sc ON sc.section_id = s.section_id
                   JOIN performance p ON p.hall_id = sc.hall_id
                   WHERE s.seat_id = NEW.seat_id AND p.performance_id = NEW.performance_id) THEN
      RAISE EXCEPTION 'seat % is not in the hall of performance %', NEW.seat_id, NEW.performance_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    INSERT INTO performance_seat (performance_id, seat_id, status, held_by_booking_id, status_since)
    VALUES (NEW.performance_id, NEW.seat_id, 'AVAILABLE', NULL, NEW.changed_at);

    UPDATE performance SET seats_remaining = seats_remaining + 1
    WHERE performance_id = NEW.performance_id;
    RETURN NEW;
  END IF;

  -- A change of an existing seat status.
  IF NEW.old_status IS NULL THEN
    NEW.old_status := cur.status;
  ELSIF NEW.old_status <> cur.status THEN
    RAISE EXCEPTION 'seat % of performance % is % now, not % (status changed in the meantime)',
      NEW.seat_id, NEW.performance_id, cur.status, NEW.old_status
      USING ERRCODE = 'serialization_failure';
  END IF;

  IF NEW.changed_at < cur.status_since THEN
    RAISE EXCEPTION 'seat % of performance %: change at % is before its current status (since %)',
      NEW.seat_id, NEW.performance_id, NEW.changed_at, cur.status_since
      USING ERRCODE = 'check_violation';
  END IF;

  -- Releases are always done for the booking that holds the seat.
  IF NEW.old_status IN ('HELD', 'SOLD') THEN
    IF NEW.booking_id IS NULL THEN
      NEW.booking_id := cur.held_by_booking_id;
    ELSIF NEW.booking_id <> cur.held_by_booking_id THEN
      RAISE EXCEPTION 'seat % of performance % is % by booking %, not by booking %',
        NEW.seat_id, NEW.performance_id, cur.status, cur.held_by_booking_id, NEW.booking_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF NEW.booking_id IS NOT NULL THEN
    SELECT status, performance_id INTO b_status, b_perf FROM booking WHERE booking_id = NEW.booking_id;
    IF NEW.new_status IN ('HELD', 'SOLD') AND b_perf IS DISTINCT FROM NEW.performance_id THEN
      RAISE EXCEPTION 'seat % of performance %: booking % is for performance %, not for this one',
        NEW.seat_id, NEW.performance_id, NEW.booking_id, b_perf
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  transition := NEW.old_status || ' -> ' || NEW.new_status;
  CASE transition
    WHEN 'AVAILABLE -> HELD' THEN
      IF b_status IS DISTINCT FROM 'HELD' THEN
        RAISE EXCEPTION 'seat % of performance %: only a HELD booking can hold a seat (booking % is %)',
          NEW.seat_id, NEW.performance_id, NEW.booking_id, coalesce(b_status::text, 'missing')
          USING ERRCODE = 'check_violation';
      END IF;
    WHEN 'AVAILABLE -> SOLD' THEN
      IF b_status IS DISTINCT FROM 'CONFIRMED' THEN
        RAISE EXCEPTION 'seat % of performance %: an available seat can be sold directly only to a CONFIRMED booking that is moved (booking % is %)',
          NEW.seat_id, NEW.performance_id, NEW.booking_id, coalesce(b_status::text, 'missing')
          USING ERRCODE = 'check_violation';
      END IF;
    WHEN 'AVAILABLE -> BLOCKED', 'BLOCKED -> AVAILABLE' THEN
      IF NEW.booking_id IS NOT NULL THEN
        RAISE EXCEPTION 'seat % of performance %: blocking and unblocking is not done for a booking',
          NEW.seat_id, NEW.performance_id
          USING ERRCODE = 'check_violation';
      END IF;
    WHEN 'HELD -> SOLD', 'HELD -> AVAILABLE', 'SOLD -> AVAILABLE' THEN
      NULL;   -- holder already checked above
    ELSE
      RAISE EXCEPTION 'seat % of performance %: status change % is not allowed',
        NEW.seat_id, NEW.performance_id, transition
        USING ERRCODE = 'check_violation';
  END CASE;

  UPDATE performance_seat
  SET status             = NEW.new_status,
      held_by_booking_id = CASE WHEN NEW.new_status IN ('HELD', 'SOLD') THEN NEW.booking_id END,
      status_since       = NEW.changed_at
  WHERE performance_id = NEW.performance_id AND seat_id = NEW.seat_id;

  IF NEW.new_status = 'AVAILABLE' OR NEW.old_status = 'AVAILABLE' THEN
    UPDATE performance
    SET seats_remaining = seats_remaining + CASE WHEN NEW.new_status = 'AVAILABLE' THEN 1 ELSE -1 END
    WHERE performance_id = NEW.performance_id;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER seat_status_change
  BEFORE INSERT ON seat_status_history
  FOR EACH ROW EXECUTE FUNCTION trg_seat_status_change();

-- ---------------------------------------------------------------------------
-- Trigger 2: booking status (BR2, BR3)
--
-- BEFORE INSERT: a new booking starts HELD with total 0.
-- BEFORE UPDATE OF status: only these moves are allowed
--     HELD -> CONFIRMED -> CHECKED_IN
--     HELD -> EXPIRED            (only after the 10-minute hold has run out)
--     HELD | CONFIRMED -> CANCELLED
--   and a confirmation (BR2) needs at least one line, must happen within
--   10 minutes of hold_started_at, and every line's seat must be HELD by this
--   booking right now.
-- AFTER UPDATE OF status: the seats follow the booking
--     CONFIRMED          -> every line's seat HELD -> SOLD
--     EXPIRED/CANCELLED  -> every seat held or sold for it -> AVAILABLE
--   as history rows dated confirmed_at / closed_at, so trigger 1 applies them.
-- The time columns themselves are checked by booking_status_ck.
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_booking_status_check()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  n_lines    integer;
  bad_seat   integer;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'HELD' THEN
      RAISE EXCEPTION 'booking % must start as HELD, not %', NEW.booking_code, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.total_amount := 0;
    RETURN NEW;
  END IF;

  IF NEW.status = OLD.status THEN
    RETURN NEW;
  END IF;

  IF NOT ((OLD.status, NEW.status) IN (('HELD', 'CONFIRMED'), ('HELD', 'EXPIRED'), ('HELD', 'CANCELLED'),
                                         ('CONFIRMED', 'CHECKED_IN'), ('CONFIRMED', 'CANCELLED'))) THEN
    RAISE EXCEPTION 'booking % cannot move from % to %', OLD.booking_code, OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'CONFIRMED' THEN
    SELECT count(*) INTO n_lines FROM booking_line WHERE booking_id = NEW.booking_id;
    IF n_lines = 0 THEN
      RAISE EXCEPTION 'booking % has no lines and cannot be confirmed', NEW.booking_code
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.confirmed_at > NEW.hold_started_at + interval '10 minutes' THEN
      RAISE EXCEPTION 'booking %: hold started at % has expired; confirmation at % is too late',
        NEW.booking_code, NEW.hold_started_at, NEW.confirmed_at
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT bl.seat_id INTO bad_seat
    FROM booking_line bl
    LEFT JOIN performance_seat ps
           ON ps.performance_id = NEW.performance_id AND ps.seat_id = bl.seat_id
    WHERE bl.booking_id = NEW.booking_id
      AND (ps.status IS DISTINCT FROM 'HELD' OR ps.held_by_booking_id IS DISTINCT FROM NEW.booking_id)
    LIMIT 1;
    IF FOUND THEN
      RAISE EXCEPTION 'booking %: seat % is not HELD by this booking and cannot be confirmed',
        NEW.booking_code, bad_seat
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF NEW.status = 'EXPIRED' AND NEW.closed_at < NEW.hold_started_at + interval '10 minutes' THEN
    RAISE EXCEPTION 'booking %: hold started at % has not run out yet at %',
      NEW.booking_code, NEW.hold_started_at, NEW.closed_at
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER booking_status_check
  BEFORE INSERT OR UPDATE OF status ON booking
  FOR EACH ROW EXECUTE FUNCTION trg_booking_status_check();

CREATE FUNCTION trg_booking_status_seats()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.status = 'CONFIRMED' THEN
    INSERT INTO seat_status_history (performance_id, seat_id, old_status, new_status, booking_id, changed_at, reason)
    SELECT NEW.performance_id, bl.seat_id, 'HELD', 'SOLD', NEW.booking_id, NEW.confirmed_at, 'booking confirmed'
    FROM booking_line bl
    WHERE bl.booking_id = NEW.booking_id
    ORDER BY bl.seat_id;                      -- fixed lock order
  ELSIF NEW.status IN ('EXPIRED', 'CANCELLED') THEN
    INSERT INTO seat_status_history (performance_id, seat_id, old_status, new_status, booking_id, changed_at, reason)
    SELECT ps.performance_id, ps.seat_id, ps.status, 'AVAILABLE', NEW.booking_id, NEW.closed_at,
           'booking ' || lower(NEW.status::text)
    FROM performance_seat ps
    WHERE ps.held_by_booking_id = NEW.booking_id
    ORDER BY ps.seat_id;
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER booking_status_seats
  AFTER UPDATE OF status ON booking
  FOR EACH ROW
  WHEN (NEW.status IS DISTINCT FROM OLD.status)
  EXECUTE FUNCTION trg_booking_status_seats();

-- ---------------------------------------------------------------------------
-- Trigger 3: booking line price and booking total (BR4, BR9)
--
-- BEFORE INSERT: lines are added only while the booking is HELD; the seat must
--   be in the hall of the booking's performance; unit_price is always taken
--   from the price list of that performance for the seat's category (a value
--   given by the caller is ignored); line_no is numbered if left empty.
-- BEFORE UPDATE: booking and line number never change and unit_price stays
--   the price paid at booking time (BR4); a new seat must again be in the
--   hall of the booking's performance.
-- AFTER INSERT/UPDATE/DELETE on booking_line and promo_redemption: the stored
--   booking.total_amount is recomputed with booking_total().
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_booking_line_price()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  b        booking%ROWTYPE;
  v_hall   integer;
  v_cat    text;
  v_price  numeric(12,2);
BEGIN
  SELECT * INTO b FROM booking WHERE booking_id = NEW.booking_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'booking % does not exist', NEW.booking_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.booking_id <> OLD.booking_id OR NEW.line_no <> OLD.line_no THEN
      RAISE EXCEPTION 'line % of booking %: booking and line number cannot change',
        OLD.line_no, b.booking_code
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.unit_price := OLD.unit_price;          -- BR4: price stays as booked
  ELSIF b.status <> 'HELD' THEN
    RAISE EXCEPTION 'booking % is %; lines can only be added while it is HELD',
      b.booking_code, b.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT sc.hall_id, sc.category_code INTO v_hall, v_cat
  FROM seat s JOIN section sc ON sc.section_id = s.section_id
  WHERE s.seat_id = NEW.seat_id;

  IF v_hall IS DISTINCT FROM (SELECT hall_id FROM performance WHERE performance_id = b.performance_id) THEN
    RAISE EXCEPTION 'booking %: seat % is not in the hall of its performance', b.booking_code, NEW.seat_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  IF TG_OP = 'INSERT' THEN
    SELECT price INTO v_price
    FROM price_list
    WHERE performance_id = b.performance_id AND category_code = v_cat;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'booking %: performance % has no price for category %',
        b.booking_code, b.performance_id, v_cat
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.unit_price := v_price;

    IF NEW.line_no IS NULL THEN
      SELECT coalesce(max(line_no), 0) + 1 INTO NEW.line_no
      FROM booking_line WHERE booking_id = NEW.booking_id;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER booking_line_price
  BEFORE INSERT OR UPDATE ON booking_line
  FOR EACH ROW EXECUTE FUNCTION trg_booking_line_price();

-- Recomputes the stored total of every booking touched by the statement.
-- Statement-level with transition tables, so inserting 5 lines updates the
-- booking once, not 5 times.
CREATE FUNCTION trg_booking_total_refresh()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    UPDATE booking b
    SET total_amount = booking_total(b.booking_id)
    WHERE b.booking_id IN (SELECT booking_id FROM new_rows)
      AND b.total_amount IS DISTINCT FROM booking_total(b.booking_id);
  END IF;
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    UPDATE booking b
    SET total_amount = booking_total(b.booking_id)
    WHERE b.booking_id IN (SELECT booking_id FROM old_rows)
      AND b.total_amount IS DISTINCT FROM booking_total(b.booking_id);
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER booking_line_total_ins
  AFTER INSERT ON booking_line
  REFERENCING NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION trg_booking_total_refresh();

CREATE TRIGGER booking_line_total_upd
  AFTER UPDATE ON booking_line
  REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION trg_booking_total_refresh();

CREATE TRIGGER booking_line_total_del
  AFTER DELETE ON booking_line
  REFERENCING OLD TABLE AS old_rows
  FOR EACH STATEMENT EXECUTE FUNCTION trg_booking_total_refresh();

CREATE TRIGGER promo_redemption_total_ins
  AFTER INSERT ON promo_redemption
  REFERENCING NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION trg_booking_total_refresh();

CREATE TRIGGER promo_redemption_total_upd
  AFTER UPDATE ON promo_redemption
  REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION trg_booking_total_refresh();

CREATE TRIGGER promo_redemption_total_del
  AFTER DELETE ON promo_redemption
  REFERENCING OLD TABLE AS old_rows
  FOR EACH STATEMENT EXECUTE FUNCTION trg_booking_total_refresh();

-- ---------------------------------------------------------------------------
-- Trigger 4: audit log (BR11)
--
-- AFTER UPDATE OR DELETE on price_list and on organizer: one audit_log row
-- per changed row with the key of the row, the old and new values of the
-- audited columns as jsonb, current_user and now(). An UPDATE that does not
-- change an audited column (e.g. only an organizer's phone) is not logged.
-- A new price-list row or organizer is not a change of a price or of a
-- contract and is not logged either.
--   TG_ARGV[0] = key columns, TG_ARGV[1] = audited columns (comma-separated)
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_audit()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  key_cols   text[] := string_to_array(TG_ARGV[0], ',');
  data_cols  text[] := string_to_array(TG_ARGV[1], ',');
  row_j      jsonb;
  old_j      jsonb;
  new_j      jsonb;
BEGIN
  IF TG_OP = 'DELETE' THEN
    row_j := to_jsonb(OLD);
  ELSE
    row_j := to_jsonb(NEW);
    SELECT jsonb_object_agg(c, to_jsonb(NEW) -> c) INTO new_j FROM unnest(data_cols) c;
  END IF;
  SELECT jsonb_object_agg(c, to_jsonb(OLD) -> c) INTO old_j FROM unnest(data_cols) c;

  IF TG_OP = 'UPDATE' AND old_j = new_j THEN
    RETURN NULL;                               -- no audited column changed
  END IF;

  INSERT INTO audit_log (table_name, operation, row_key, old_data, new_data, changed_by, changed_at)
  SELECT TG_TABLE_NAME, TG_OP, jsonb_object_agg(c, row_j -> c), old_j, new_j, current_user, now()
  FROM unnest(key_cols) c;
  RETURN NULL;
END;
$$;

CREATE TRIGGER price_list_audit
  AFTER UPDATE OR DELETE ON price_list
  FOR EACH ROW EXECUTE FUNCTION trg_audit('performance_id,category_code', 'category_code,price');

CREATE TRIGGER organizer_contract_audit
  AFTER UPDATE OR DELETE ON organizer
  FOR EACH ROW EXECUTE FUNCTION trg_audit('organizer_id',
                                          'commission_rate,contract_fee,contract_start,contract_end');
