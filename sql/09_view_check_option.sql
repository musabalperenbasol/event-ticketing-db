-- 09_view_check_option.sql
-- Demonstration of the updatable view v_box_office_staff (04_views.sql) and
-- of the changes its WITH CHECK OPTION rejects. Runs after the seed; every
-- change is rolled back at the end, so the data stays as the seed left it.
--
-- Allowed:   update a clerk's phone through the view; insert a new clerk
--            (job comes from the view's default BOX_OFFICE_CLERK).
-- Rejected:  update a clerk's job to USHER; insert a row with job DOOR_STAFF
--            (the new rows would not be visible in the view).
-- Invisible: an update through the view never reaches rows outside it
--            (a door staff member is not changed: 0 rows).
-- If a rejected change goes through, the script raises an error and the
-- build fails.

SET search_path = ticket;

BEGIN;

-- Allowed: the new row is still a box-office clerk.
UPDATE v_box_office_staff
SET phone = '+902120009999'
WHERE staff_no = (SELECT min(staff_no) FROM v_box_office_staff)
RETURNING staff_no, first_name, last_name, job, phone AS new_phone;

-- Allowed: job is filled with the view's default.
INSERT INTO v_box_office_staff (staff_no, first_name, last_name, email, phone, venue_id, hired_on)
SELECT 'S-999', 'Ece', 'Yalçın', 'ece.yalcin@ladin.example', '+902120001234', venue_id, DATE '2026-12-01'
FROM venue WHERE venue_code = 'IST-01'
RETURNING staff_no, first_name, last_name, job;

-- Invisible: a door staff member cannot be reached through the view.
WITH changed AS (
  UPDATE v_box_office_staff SET phone = '+902120000000'
  WHERE staff_id = (SELECT min(staff_id) FROM staff WHERE job = 'DOOR_STAFF')
  RETURNING 1
)
SELECT count(*) AS door_staff_rows_changed FROM changed;

-- Rejected: both changes would move the row out of the view.
DO $$
DECLARE
  clerk text := (SELECT min(staff_no) FROM v_box_office_staff);
BEGIN
  BEGIN
    UPDATE v_box_office_staff SET job = 'USHER' WHERE staff_no = clerk;
    RAISE EXCEPTION 'WITH CHECK OPTION did not reject changing clerk % to USHER', clerk;
  EXCEPTION WHEN with_check_option_violation THEN
    RAISE NOTICE 'rejected as expected: UPDATE job = USHER for clerk %: %', clerk, SQLERRM;
  END;

  BEGIN
    INSERT INTO v_box_office_staff (staff_no, first_name, last_name, email, phone, job, hired_on)
    VALUES ('S-998', 'Kaan', 'Er', 'kaan.er@ladin.example', '+902120005678', 'DOOR_STAFF', DATE '2026-12-01');
    RAISE EXCEPTION 'WITH CHECK OPTION did not reject inserting a DOOR_STAFF row';
  EXCEPTION WHEN with_check_option_violation THEN
    RAISE NOTICE 'rejected as expected: INSERT with job = DOOR_STAFF: %', SQLERRM;
  END;
END;
$$;

ROLLBACK;
