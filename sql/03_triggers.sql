-- 03_triggers.sql
-- Triggers that keep the stored state consistent:
--   trigger 1  seat_status_history -> performance_seat + performance.seats_remaining (BR1, BR6)
--   guards     the derived columns (current seat status, seats_remaining)
--              can only be changed by these triggers
-- (Triggers 2 and 3 for bookings and trigger 4 for the audit log follow later.)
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
    SELECT status INTO b_status FROM booking WHERE booking_id = NEW.booking_id;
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
