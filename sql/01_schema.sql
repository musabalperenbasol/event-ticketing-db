-- 01_schema.sql
-- Tables, keys and integrity constraints of the Ladin Tickets database.
-- Every object lives in schema "ticket".
--
-- Referential actions (BR10):
--   * ON DELETE RESTRICT  on master data (venue, hall, section, seat, organizer,
--     event, ticket category, staff, customer, promo code) and on bookings,
--     payments and booking lines: anything referenced by performances,
--     bookings, payments, refunds or check-ins cannot be deleted.
--   * ON DELETE CASCADE   only where the child is part of its parent and has no
--     meaning alone (event subtype rows; a performance's price list, seat
--     statuses, seat history and usher assignments; a booking's lines).
--     A performance can only be deleted while it has no bookings, because
--     booking.performance_id is RESTRICT.
--   * ON DELETE SET NULL  for optional links whose loss does not break history
--     (staff.supervisor_id).
--   * ON UPDATE NO ACTION (default) everywhere: keys are surrogate identity
--     columns or fixed codes and are never updated.

CREATE SCHEMA ticket;
SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- app_user(): the user a change is recorded for (seat history, audit log,
-- door staff of a check-in).
-- The procedures and trigger functions run as SECURITY DEFINER (05_security),
-- and inside them current_user is the owner of the function, not the person
-- who called it. The role the session acts as is still known: the role set by
-- SET ROLE, or else the login user (session_user).
-- ---------------------------------------------------------------------------
CREATE FUNCTION app_user()
RETURNS text
LANGUAGE sql
STABLE
AS $$
  SELECT CASE WHEN current_setting('role') = 'none' THEN session_user::text
              ELSE current_setting('role') END;
$$;

-- ---------------------------------------------------------------------------
-- Types and domains
-- ---------------------------------------------------------------------------

-- Current status of one seat for one performance (BR1, BR6).
CREATE TYPE seat_status AS ENUM ('AVAILABLE', 'HELD', 'SOLD', 'BLOCKED');

-- Booking life cycle (BR3).
CREATE TYPE booking_status AS ENUM ('HELD', 'CONFIRMED', 'CHECKED_IN', 'EXPIRED', 'CANCELLED');

-- Kind of event = discriminator of the specialization.
CREATE TYPE event_kind AS ENUM ('CONCERT', 'THEATRE', 'FILM');

-- Money in TRY, never negative, two decimals (kuruş).
CREATE DOMAIN amount AS numeric(12,2)
  CHECK (VALUE >= 0);

-- Strictly positive money (prices, payments, refunds).
CREATE DOMAIN positive_amount AS numeric(12,2)
  CHECK (VALUE > 0);

-- Simple e-mail format check; stored as typed, uniqueness is case-insensitive
-- (see the unique indexes on lower(email)).
CREATE DOMAIN email_address AS text
  CHECK (VALUE ~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$');

-- ---------------------------------------------------------------------------
-- Venues, halls, sections, seats
-- ---------------------------------------------------------------------------

CREATE TABLE venue (
  venue_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  venue_code  text    NOT NULL UNIQUE CHECK (venue_code ~ '^[A-Z]{3}-[0-9]{2}$'),   -- e.g. IST-01
  name        text    NOT NULL,
  city        text    NOT NULL,
  address     text    NOT NULL,
  is_partner  boolean NOT NULL DEFAULT false,      -- false = owned by Ladin
  UNIQUE (name, city)
);

CREATE TABLE hall (
  hall_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  venue_id   integer NOT NULL REFERENCES venue ON DELETE RESTRICT,
  hall_code  text    NOT NULL UNIQUE CHECK (hall_code ~ '^[A-Z]{3}[0-9]{2}-[A-Z0-9]{1,4}$'),  -- e.g. IST01-H1
  name       text    NOT NULL,
  UNIQUE (venue_id, name)
);

-- Price tiers. Natural key: the category code itself.
CREATE TABLE ticket_category (
  category_code text     PRIMARY KEY CHECK (category_code ~ '^[A-Z0-9]{2,6}$'),     -- VIP, CAT1, ...
  name          text     NOT NULL UNIQUE,
  rank_order    smallint NOT NULL UNIQUE CHECK (rank_order > 0)                      -- 1 = most expensive
);

CREATE TABLE section (
  section_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  hall_id        integer NOT NULL REFERENCES hall ON DELETE RESTRICT,
  section_code   text    NOT NULL CHECK (section_code ~ '^[A-Z]{2,4}[0-9]?$'),       -- PAR, BAL, BOX1
  name           text    NOT NULL,                                                   -- Stalls, Balcony, ...
  category_code  text    NOT NULL REFERENCES ticket_category ON DELETE RESTRICT,
  UNIQUE (hall_id, section_code),
  UNIQUE (hall_id, name),
  UNIQUE (section_id, hall_id)              -- target of usher_assignment's (section, hall) FK
);

-- Weak entity: a seat is identified inside its section by row and number.
-- The identifying key (section_id, row_label, seat_number) is the primary key.
-- seat_id is an extra candidate key (UNIQUE) because the required procedures
-- take seats as integer[] (hold_seats, move_booking).
CREATE TABLE seat (
  section_id   integer  NOT NULL REFERENCES section ON DELETE RESTRICT,
  row_label    text     NOT NULL CHECK (row_label ~ '^[A-Z]{1,2}$'),
  seat_number  smallint NOT NULL CHECK (seat_number BETWEEN 1 AND 200),
  seat_id      integer  GENERATED ALWAYS AS IDENTITY UNIQUE,
  PRIMARY KEY (section_id, row_label, seat_number)
);

-- ---------------------------------------------------------------------------
-- Organizers, events (with specialization), performances, price lists
-- ---------------------------------------------------------------------------

-- commission_rate and contract_fee are the confidential contract terms (BR12).
CREATE TABLE organizer (
  organizer_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name             text    NOT NULL UNIQUE,
  kind             text    NOT NULL CHECK (kind IN ('PRODUCTION', 'PROMOTER', 'DISTRIBUTOR')),
  tax_no           char(10) NOT NULL UNIQUE CHECK (tax_no ~ '^[0-9]{10}$'),
  email            email_address NOT NULL,
  phone            text    NOT NULL,
  city             text    NOT NULL,
  commission_rate  numeric(5,2) NOT NULL CHECK (commission_rate BETWEEN 0 AND 50),   -- % of ticket sales
  contract_fee     amount  NOT NULL,                                                  -- yearly fee in TRY
  contract_start   date    NOT NULL,
  contract_end     date    NOT NULL,
  CHECK (contract_end > contract_start)
);
CREATE UNIQUE INDEX organizer_email_uk ON organizer (lower(email));

-- Supertype. (event_id, kind) is also UNIQUE so that each subtype table can
-- reference it together with a fixed kind: this makes the specialization
-- disjoint (an event can only have the subtype row of its own kind).
CREATE TABLE event (
  event_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_code     text    NOT NULL UNIQUE CHECK (event_code ~ '^E-[0-9]{3,5}$'),
  organizer_id   integer NOT NULL REFERENCES organizer ON DELETE RESTRICT,
  title          text    NOT NULL,
  kind           event_kind NOT NULL,
  duration_min   smallint NOT NULL CHECK (duration_min BETWEEN 30 AND 600),
  description    text,
  UNIQUE (event_id, kind)
);

CREATE TABLE concert (
  event_id  integer    PRIMARY KEY,
  kind      event_kind NOT NULL DEFAULT 'CONCERT' CHECK (kind = 'CONCERT'),
  artist    text       NOT NULL,
  genre     text       NOT NULL,
  FOREIGN KEY (event_id, kind) REFERENCES event (event_id, kind) ON DELETE CASCADE
);

CREATE TABLE theatre_play (
  event_id    integer    PRIMARY KEY,
  kind        event_kind NOT NULL DEFAULT 'THEATRE' CHECK (kind = 'THEATRE'),
  playwright  text       NOT NULL,
  director    text       NOT NULL,
  age_limit   smallint   NOT NULL DEFAULT 0 CHECK (age_limit BETWEEN 0 AND 18),
  FOREIGN KEY (event_id, kind) REFERENCES event (event_id, kind) ON DELETE CASCADE
);

CREATE TABLE film_screening (
  event_id    integer    PRIMARY KEY,
  kind        event_kind NOT NULL DEFAULT 'FILM' CHECK (kind = 'FILM'),
  film_title  text       NOT NULL,
  language    char(2)    NOT NULL CHECK (language ~ '^[a-z]{2}$'),     -- ISO 639-1: tr, en, fr...
  subtitled   boolean    NOT NULL DEFAULT false,
  FOREIGN KEY (event_id, kind) REFERENCES event (event_id, kind) ON DELETE CASCADE
);

-- seats_remaining = number of AVAILABLE seats; it is a balance column kept up
-- to date only by the seat-status trigger (BR1, BR6).
CREATE TABLE performance (
  performance_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  performance_code  text    NOT NULL UNIQUE CHECK (performance_code ~ '^P-[0-9]{4,6}$'),
  event_id          integer NOT NULL REFERENCES event ON DELETE RESTRICT,
  hall_id           integer NOT NULL REFERENCES hall  ON DELETE RESTRICT,
  starts_at         timestamptz NOT NULL,
  ends_at           timestamptz NOT NULL,
  seats_remaining   integer NOT NULL DEFAULT 0 CHECK (seats_remaining >= 0),
  CHECK (ends_at > starts_at),
  UNIQUE (hall_id, starts_at),              -- a hall cannot start two performances at once
  UNIQUE (performance_id, hall_id)          -- target of usher_assignment's (performance, hall) FK
);

-- M:N between performance and ticket category with attribute price.
-- Deleting a performance (only possible without bookings) deletes its price list (BR10).
CREATE TABLE price_list (
  performance_id  integer NOT NULL REFERENCES performance ON DELETE CASCADE,
  category_code   text    NOT NULL REFERENCES ticket_category ON DELETE RESTRICT,
  price           positive_amount NOT NULL,
  PRIMARY KEY (performance_id, category_code)
);

-- ---------------------------------------------------------------------------
-- Staff (recursive supervisor relationship)
-- ---------------------------------------------------------------------------

CREATE TABLE staff (
  staff_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  staff_no       text    NOT NULL UNIQUE CHECK (staff_no ~ '^S-[0-9]{3}$'),
  first_name     text    NOT NULL,
  last_name      text    NOT NULL,
  email          email_address NOT NULL,
  phone          text    NOT NULL,
  job            text    NOT NULL CHECK (job IN ('ADMIN', 'MANAGER', 'BOX_OFFICE_CLERK', 'DOOR_STAFF',
                                                 'USHER', 'EVENT_PLANNER', 'FINANCE_OFFICER',
                                                 'MARKETING_OFFICER')),
  venue_id       integer REFERENCES venue ON DELETE RESTRICT,           -- NULL = head office
  supervisor_id  integer REFERENCES staff ON DELETE SET NULL,           -- NULL = top of the hierarchy
  db_user        text    UNIQUE,                                         -- login role of this person, if any
  hired_on       date    NOT NULL,
  CHECK (supervisor_id <> staff_id),
  UNIQUE (staff_id, job)                    -- target of usher_assignment's (staff, job) FK
);
CREATE UNIQUE INDEX staff_email_uk ON staff (lower(email));

-- ---------------------------------------------------------------------------
-- Customers and bookings
-- ---------------------------------------------------------------------------

CREATE TABLE customer (
  customer_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  first_name     text    NOT NULL,
  last_name      text    NOT NULL,
  email          email_address NOT NULL,
  phone          text    CHECK (phone ~ '^\+90[0-9]{10}$'),              -- optional, +905321234567
  city           text    NOT NULL,
  birth_date     date    CHECK (birth_date > DATE '1900-01-01'),
  registered_at  timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX customer_email_uk ON customer (lower(email));
CREATE UNIQUE INDEX customer_phone_uk ON customer (phone);              -- NULLs are allowed many times

-- One booking = one customer, one performance (assumption 2).
-- clerk_id is empty for online bookings and filled for box-office sales.
-- total_amount is a stored balance kept up to date only by trigger 3 (BR9).
-- The time columns must match the status (BR3), so a row can never say
-- e.g. CONFIRMED without a confirmation time.
CREATE TABLE booking (
  booking_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  booking_code     text    NOT NULL UNIQUE CHECK (booking_code ~ '^B-[0-9]{6}$'),
  customer_id      integer NOT NULL REFERENCES customer    ON DELETE RESTRICT,
  performance_id   integer NOT NULL REFERENCES performance ON DELETE RESTRICT,
  channel          text    NOT NULL CHECK (channel IN ('ONLINE', 'BOX_OFFICE')),
  clerk_id         integer REFERENCES staff ON DELETE RESTRICT,
  status           booking_status NOT NULL DEFAULT 'HELD',
  hold_started_at  timestamptz NOT NULL DEFAULT now(),
  confirmed_at     timestamptz,
  closed_at        timestamptz,                                 -- time of EXPIRED or CANCELLED
  total_amount     amount  NOT NULL DEFAULT 0,
  UNIQUE (booking_id, performance_id),                          -- target of the seat FKs below
  CONSTRAINT booking_clerk_ck   CHECK ((channel = 'BOX_OFFICE') = (clerk_id IS NOT NULL)),
  CONSTRAINT booking_times_ck   CHECK (confirmed_at >= hold_started_at AND closed_at >= hold_started_at),
  CONSTRAINT booking_status_ck  CHECK (CASE status
           WHEN 'HELD'       THEN confirmed_at IS NULL     AND closed_at IS NULL
           WHEN 'CONFIRMED'  THEN confirmed_at IS NOT NULL AND closed_at IS NULL
           WHEN 'CHECKED_IN' THEN confirmed_at IS NOT NULL AND closed_at IS NULL
           WHEN 'EXPIRED'    THEN confirmed_at IS NULL     AND closed_at IS NOT NULL
           WHEN 'CANCELLED'  THEN closed_at IS NOT NULL
         END)
);

-- Weak entity: a line is identified by its booking and a line number.
-- One line = one seat = one ticket. unit_price is copied from the price list
-- when the line is inserted (trigger 3) and never recomputed (BR4). The ticket
-- category is not stored: it follows from the seat (seat -> section -> category),
-- and storing it here would break BCNF (see docs/mapping.md, B4).
CREATE TABLE booking_line (
  booking_id     integer  NOT NULL REFERENCES booking ON DELETE CASCADE,
  line_no        smallint NOT NULL CHECK (line_no BETWEEN 1 AND 50),
  seat_id        integer  NOT NULL REFERENCES seat (seat_id) ON DELETE RESTRICT,
  unit_price     positive_amount NOT NULL,
  PRIMARY KEY (booking_id, line_no),
  -- A seat once per booking. Checked at the end of each statement, so that
  -- move_booking can swap the seats of two lines in one UPDATE (BR7).
  CONSTRAINT booking_line_seat_uk UNIQUE (booking_id, seat_id) DEFERRABLE INITIALLY IMMEDIATE
);

-- ---------------------------------------------------------------------------
-- Seat status per performance and its history (BR1, BR6)
-- ---------------------------------------------------------------------------

-- Current status of every seat of the hall for one performance: exactly one
-- row per (performance, seat), so a seat has exactly one current status (BR1).
-- A HELD or SOLD seat names the booking that holds it; the composite FK makes
-- sure that booking is for the same performance. Rows are changed only by
-- trigger 1 when a history row is inserted (BR6).
CREATE TABLE performance_seat (
  performance_id      integer     NOT NULL REFERENCES performance ON DELETE CASCADE,
  seat_id             integer     NOT NULL REFERENCES seat (seat_id) ON DELETE RESTRICT,
  status              seat_status NOT NULL DEFAULT 'AVAILABLE',
  held_by_booking_id  integer,
  status_since        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (performance_id, seat_id),
  FOREIGN KEY (held_by_booking_id, performance_id)
    REFERENCES booking (booking_id, performance_id) ON DELETE RESTRICT,
  CONSTRAINT performance_seat_holder_ck CHECK ((status IN ('HELD', 'SOLD')) = (held_by_booking_id IS NOT NULL))
);

-- Insert-only log of every status change (UPDATE/DELETE revoked in 05_security).
-- old_status is NULL only for the first row of a seat (its creation).
-- Deleting a performance (only possible without bookings) deletes its seat
-- statuses and, through them, this history (BR10).
-- booking_id references the booking alone, not (booking, performance): a
-- booking moved to another performance (move_booking, BR7) keeps its history
-- rows of the old performance. The current status still cannot point to a
-- booking of another performance: performance_seat's composite FK checks it.
CREATE TABLE seat_status_history (
  history_id      bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  performance_id  integer     NOT NULL,
  seat_id         integer     NOT NULL,
  old_status      seat_status,
  new_status      seat_status NOT NULL,
  booking_id      integer     REFERENCES booking ON DELETE RESTRICT,  -- booking that caused the change
  changed_at      timestamptz NOT NULL DEFAULT now(),
  changed_by      text        NOT NULL DEFAULT app_user(),
  reason          text,
  FOREIGN KEY (performance_id, seat_id)
    REFERENCES performance_seat ON DELETE CASCADE,
  CONSTRAINT history_change_ck CHECK (old_status IS DISTINCT FROM new_status),
  CONSTRAINT history_holder_ck CHECK (new_status NOT IN ('HELD', 'SOLD') OR booking_id IS NOT NULL)
);

-- ---------------------------------------------------------------------------
-- Promo codes (BR5)
-- ---------------------------------------------------------------------------

CREATE TABLE promo_code (
  promo_code_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code             text    NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9]{4,20}$'),
  description      text    NOT NULL,
  discount_pct     numeric(5,2) NOT NULL CHECK (discount_pct > 0 AND discount_pct <= 100),
  valid_from       timestamptz NOT NULL,
  valid_to         timestamptz NOT NULL,
  max_redemptions  integer NOT NULL CHECK (max_redemptions > 0),
  created_by       integer REFERENCES staff ON DELETE RESTRICT,
  CONSTRAINT promo_code_period_ck CHECK (valid_from < valid_to)
);

-- A booking uses at most one code: booking_id is the primary key (BR5).
-- discount_pct is copied at redemption time, like the line prices (BR4),
-- so a later change of the code does not change existing bookings.
CREATE TABLE promo_redemption (
  booking_id     integer NOT NULL PRIMARY KEY REFERENCES booking ON DELETE RESTRICT,
  promo_code_id  integer NOT NULL REFERENCES promo_code ON DELETE RESTRICT,
  discount_pct   numeric(5,2) NOT NULL CHECK (discount_pct > 0 AND discount_pct <= 100),
  redeemed_at    timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- Payments and refunds (BR8, BR9)
-- ---------------------------------------------------------------------------

CREATE TABLE payment (
  payment_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  booking_id  integer NOT NULL REFERENCES booking ON DELETE RESTRICT,
  amount      positive_amount NOT NULL,
  method      text    NOT NULL CHECK (method IN ('CARD', 'CASH', 'GIFT_VOUCHER')),
  reference   text,                                             -- card authorisation / voucher no
  paid_at     timestamptz NOT NULL DEFAULT now(),
  clerk_id    integer REFERENCES staff ON DELETE RESTRICT,      -- empty for online payments
  CHECK (method <> 'CASH' OR clerk_id IS NOT NULL),             -- cash only at the box office
  CHECK (method = 'CASH' OR reference IS NOT NULL)
);

-- A booking can be refunded in several parts; the total refunded is checked
-- against the total paid of the booking when a refund is inserted (BR8).
CREATE TABLE refund (
  refund_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  booking_id   integer NOT NULL REFERENCES booking ON DELETE RESTRICT,
  amount       positive_amount NOT NULL,
  reason       text    NOT NULL,
  refunded_at  timestamptz NOT NULL DEFAULT now(),
  staff_id     integer REFERENCES staff ON DELETE RESTRICT
);

-- ---------------------------------------------------------------------------
-- Check-in and ushers
-- ---------------------------------------------------------------------------

-- At most one check-in per ticket: the key is the booking line (BR3).
CREATE TABLE check_in (
  booking_id      integer  NOT NULL,
  line_no         smallint NOT NULL,
  door_staff_id   integer  NOT NULL REFERENCES staff ON DELETE RESTRICT,
  gate            text     NOT NULL CHECK (gate ~ '^G[0-9]{1,2}$'),   -- G1, G2, ...
  checked_in_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (booking_id, line_no),
  FOREIGN KEY (booking_id, line_no) REFERENCES booking_line ON DELETE RESTRICT
);

-- M:N staff x performance with attribute section (see B3 in normalization.md).
-- Keys: an usher works at most once per performance (PK), and a section has
-- at most one usher per performance (UNIQUE). hall_id and job are fixed helper
-- columns so that plain foreign keys can check that the section is in the
-- performance's hall and that the staff member is an usher.
CREATE TABLE usher_assignment (
  performance_id  integer NOT NULL,
  staff_id        integer NOT NULL,
  section_id      integer NOT NULL,
  hall_id         integer NOT NULL,
  job             text    NOT NULL DEFAULT 'USHER' CHECK (job = 'USHER'),
  PRIMARY KEY (performance_id, staff_id),
  UNIQUE (performance_id, section_id),
  FOREIGN KEY (performance_id, hall_id) REFERENCES performance (performance_id, hall_id) ON DELETE CASCADE,
  FOREIGN KEY (section_id, hall_id)     REFERENCES section (section_id, hall_id)         ON DELETE RESTRICT,
  FOREIGN KEY (staff_id, job)           REFERENCES staff (staff_id, job)                 ON DELETE RESTRICT
);

-- ---------------------------------------------------------------------------
-- Audit log (BR11)
-- ---------------------------------------------------------------------------

-- Written only by trigger 4 (price-list prices, organizer contract terms).
CREATE TABLE audit_log (
  audit_id    bigint  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name  text    NOT NULL,
  operation   text    NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
  row_key     jsonb   NOT NULL,                                 -- e.g. {"organizer_id": 3}
  old_data    jsonb,
  new_data    jsonb,
  changed_by  text    NOT NULL DEFAULT app_user(),
  changed_at  timestamptz NOT NULL DEFAULT now(),
  CHECK ((operation = 'INSERT') = (old_data IS NULL)),
  CHECK ((operation = 'DELETE') = (new_data IS NULL))
);
