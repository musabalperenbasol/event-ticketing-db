-- 01_schema.sql
-- Tables, keys and integrity constraints of the Ladin Tickets database.
-- Every object lives in schema "ticket".
--
-- Referential actions (BR10):
--   * ON DELETE RESTRICT  on master data (venue, hall, section, seat, organizer,
--     event, ticket category, staff, customer, promo code): anything referenced
--     by performances or bookings cannot be deleted.
--   * ON DELETE CASCADE   only where the child is part of its parent and has no
--     meaning alone (event subtype rows; a performance's price list, seat
--     statuses and seat history; a booking's lines).
--   * ON DELETE SET NULL  for optional links whose loss does not break history
--     (staff.supervisor_id).
--   * ON UPDATE NO ACTION (default) everywhere: keys are surrogate identity
--     columns or fixed codes and are never updated.

CREATE SCHEMA ticket;
SET search_path = ticket;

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
  UNIQUE (hall_id, name)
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
  UNIQUE (hall_id, starts_at)               -- a hall cannot start two performances at once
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
  hired_on       date    NOT NULL,
  CHECK (supervisor_id <> staff_id)
);
CREATE UNIQUE INDEX staff_email_uk ON staff (lower(email));
