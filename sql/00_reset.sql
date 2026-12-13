-- 00_reset.sql
-- Drops ONLY the project's schema and the project's roles, so the build can
-- start again from empty. Nothing else in the database or cluster is touched.

-- Database-level session defaults for this project:
--   * timezone: all venues are in Turkey (UTC+3 all year), so timestamps are
--     shown in local time;
--   * lc_messages: English server messages for the report and the demo.
--     Changing lc_messages needs superuser; without it the setting is skipped.
DO $$
BEGIN
  EXECUTE format('ALTER DATABASE %I SET timezone = %L', current_database(), 'Europe/Istanbul');
  BEGIN
    EXECUTE format('ALTER DATABASE %I SET lc_messages = %L', current_database(), 'C');
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'lc_messages not changed (needs superuser)';
  END;
END
$$;

SET timezone = 'Europe/Istanbul';
SET client_min_messages = warning;

DROP SCHEMA IF EXISTS ticket CASCADE;

-- Project roles: seven group roles and two demo login users.
-- DROP OWNED BY removes their remaining privileges in this database
-- (for example on the database itself) so that DROP ROLE succeeds.
-- Roles belong to the whole cluster: if another database built from this
-- project (e.g. the test fixture ticketing_fixture) still uses a role, the
-- role cannot be dropped; it is then kept, and 05_security.sql reuses it.
DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY[
    'demo_box_office', 'demo_door',                                   -- login users
    'ticket_admin', 'box_office_clerk', 'door_staff', 'event_planner',
    'finance_officer', 'marketing_officer', 'auditor'                 -- group roles
  ] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('DROP OWNED BY %I', r);
      BEGIN
        EXECUTE format('DROP ROLE %I', r);
      EXCEPTION WHEN dependent_objects_still_exist THEN
        RAISE NOTICE 'role % is still used in another database; it is kept and reused', r;
      END;
    END IF;
  END LOOP;
END
$$;
