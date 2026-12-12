# ER → Relational Mapping (B1) and Functional Dependencies (B4)

Schema: [`sql/01_schema.sql`](../sql/01_schema.sql). ER diagram: [ER.pdf](ER.pdf), notes in [er-notes.md](er-notes.md).
Notation: <u>underlined</u> / **PK** = primary key, FK → referenced table, UK = other candidate key (UNIQUE).

---

## B1 — Mapping rules

### 1. Strong entities → one table each
Each strong entity becomes a table with its attributes as columns. The primary key is a surrogate `integer GENERATED ALWAYS AS IDENTITY` column; the natural identifier is kept as a **UNIQUE NOT NULL** candidate key with a format CHECK, so the business key is still enforced.

| Entity | Table | PK | Other candidate keys |
|--------|-------|----|----------------------|
| Venue | `venue` | venue_id | venue_code; (name, city) |
| Hall | `hall` | hall_id | hall_code; (venue_id, name) |
| Section | `section` | section_id | (hall_id, section_code); (hall_id, name) |
| Ticket category | `ticket_category` | category_code (natural) | name; rank_order |
| Organizer | `organizer` | organizer_id | name; tax_no; lower(email) |
| Event | `event` | event_id | event_code |
| Performance | `performance` | performance_id | performance_code; (hall_id, starts_at) |
| Customer | `customer` | customer_id | lower(email); phone |
| Staff | `staff` | staff_id | staff_no; lower(email) |
| Booking | `booking` | booking_id | booking_code |
| Promo code | `promo_code` | promo_code_id | code |
| Payment | `payment` | payment_id | — |
| Refund | `refund` | refund_id | — |
| Audit log | `audit_log` | audit_id | — |

### 2. 1:N relationships → foreign key on the N side
The table on the "many" side gets the key of the "one" side as an FK column. Total participation on the N side (min 1) → the FK column is `NOT NULL`; partial (min 0) → nullable.

| Relationship | FK column | NULL? |
|--------------|-----------|-------|
| Venue has Hall | `hall.venue_id` | NOT NULL |
| Hall divided into Section | `section.hall_id` | NOT NULL |
| Category classifies Section | `section.category_code` | NOT NULL |
| Organizer puts on Event | `event.organizer_id` | NOT NULL |
| Event has Performance | `performance.event_id` | NOT NULL |
| Hall hosts Performance | `performance.hall_id` | NOT NULL |
| Customer makes Booking | `booking.customer_id` | NOT NULL |
| Performance booked for Booking | `booking.performance_id` | NOT NULL |
| Staff records Booking (clerk) | `booking.clerk_id` | NULL = online (CHECK ties it to `channel`) |
| Seat reserved by Booking line | `booking_line.seat_id` | NOT NULL |
| Booking paid by Payment | `payment.booking_id` | NOT NULL |
| Booking refunded by Refund | `refund.booking_id` | NOT NULL |
| Staff performs Check-in | `check_in.door_staff_id` | NOT NULL |
| Venue — Staff (works at) | `staff.venue_id` | NULL = head office |
| Promo code redeemed as Redemption | `promo_redemption.promo_code_id` | NOT NULL |

"Min 1" on the **one** side (e.g. every venue has ≥ 1 hall, every hall ≥ 1 section) cannot be expressed by an FK; it is a data rule checked by the consistency checks after the seed.

### 3. 1:1 relationships → FK + UNIQUE on the side with total participation
- Booking (0,1) — Promo redemption (1,1): `promo_redemption.booking_id` is the **PK** of the redemption, so a booking has at most one redemption (BR5).
- Booking line (0,1) — Check-in (1,1): `check_in` uses the line's key `(booking_id, line_no)` as its **PK** and FK, so a ticket is checked in at most once (BR3).

### 4. Weak entities → owner's key + partial key as the primary key
| Weak entity | Owner | Partial key | PK |
|-------------|-------|-------------|----|
| Seat | Section | row_label, seat_number | (section_id, row_label, seat_number) |
| Booking line | Booking | line_no | (booking_id, line_no) |

The FK to the owner is part of the PK and NOT NULL. `seat` also has `seat_id` as an extra candidate key (UNIQUE) because the required procedures take seat lists as `integer[]`; other tables reference that key. `booking_line` → `booking` is `ON DELETE CASCADE` (a line has no meaning without its booking); `seat` → `section` is `RESTRICT` (seats are master data, BR10).

### 5. M:N relationships → own table, PK = both keys, relationship attributes as columns
| Relationship | Table | PK | Attributes |
|--------------|-------|----|------------|
| Performance × Ticket category (PRICE_LIST) | `price_list` | (performance_id, category_code) | price |
| Staff × Performance (USHER_ASSIGNMENT) | `usher_assignment` | (performance_id, staff_id) | section_id (+ UK (performance_id, section_id)) |
| Performance × Seat (current status) | `performance_seat` | (performance_id, seat_id) | status, held_by_booking_id, status_since |

`performance_seat` is drawn as its own entity in the ER diagram, but structurally it is the M:N "seat has a status in a performance". `seat_status_history` is a 1:N child of it (FK `(performance_id, seat_id)`).

`usher_assignment` follows the decision of B3 (one table with composite FKs instead of a trigger): the PK says an usher works once per performance, the UNIQUE says a section has at most one usher per performance. Two helper columns make the remaining rules declarative: `hall_id` with FKs `(performance_id, hall_id) → performance` and `(section_id, hall_id) → section` forces the section to be in the performance's hall; `job` (fixed to `'USHER'`) with FK `(staff_id, job) → staff` forces the staff member to be an usher.

### 6. Recursive relationship → FK to the same table
Staff supervises Staff (1:N): `staff.supervisor_id → staff(staff_id)`, nullable (top of the hierarchy), `ON DELETE SET NULL`, `CHECK (supervisor_id <> staff_id)`.

### 7. Specialization → supertype table + one table per subtype
Event → Concert / Theatre play / Film screening (disjoint, total). The reasons for this choice against a single table are in [er-notes.md](er-notes.md).
- Each subtype table has the supertype key as **PK and FK** (`event_id`), `ON DELETE CASCADE`.
- **Disjoint:** `event` has `UNIQUE (event_id, kind)`; each subtype has a `kind` column fixed by `DEFAULT` + `CHECK (kind = '…')` and references `event (event_id, kind)`. A concert row can therefore only point to an event whose kind is `CONCERT`, so one event cannot have two subtype rows.
- **Total** (every event has its subtype row) cannot be expressed with FKs alone (it is an "at least one" rule in the other direction); it is checked by the consistency checks and kept by inserting both rows in one transaction.

### 8. Multivalued / derived attributes
- No multivalued attributes remain (the legacy `seats` list became one booking line per seat, see B2).
- Derived values stored on purpose (balance columns), each changed only by a trigger: `performance.seats_remaining` (= count of AVAILABLE seats, BR1/BR6) and `booking.total_amount` (= `booking_total()`, BR9). They are stored because they are read on every seat-map and payment screen and are checked by the consistency queries.

### 9. Referential actions (BR10)
| Parent | Children | ON DELETE |
|--------|----------|-----------|
| venue, hall, section, seat, ticket_category, organizer, event, customer, promo_code, staff | everything that references them | **RESTRICT** |
| performance | booking | **RESTRICT** (a performance with bookings cannot be deleted) |
| performance | price_list, performance_seat → seat_status_history, usher_assignment | **CASCADE** |
| event | concert, theatre_play, film_screening | CASCADE |
| booking | booking_line | CASCADE (but a booking with payments, refunds, a redemption or check-ins is blocked by those RESTRICT FKs) |
| staff (supervisor) | staff | SET NULL |

ON UPDATE is the default NO ACTION everywhere: keys are identity values or fixed codes and are never updated. Tested in a rolled-back transaction: deleting a performance without bookings removed its price list, 3 seat statuses, 3 history rows and its usher assignment; deleting a performance, venue, hall, seat, event, customer or promo code that is still in use failed with a foreign-key error.

---

## B4 — Functional dependencies and BCNF

A relation is in BCNF if for every non-trivial FD X → A, X is a superkey. For each table below I list the FDs that hold by the business rules, the candidate keys, and check every left side.

### `booking_line(booking_id, line_no, seat_id, unit_price)`
FDs:
- L1: booking_id, line_no → seat_id, unit_price (a line is one ticket)
- L2: booking_id, seat_id → line_no (a seat appears at most once per booking; with L1 also → unit_price)

FDs that do **not** hold (and why they are not keys or determinants):
- seat_id ↛ booking_id: the same seat is in many bookings over time (other performances, expired or cancelled bookings).
- booking_id ↛ seat_id: a booking has several lines.
- (performance, category) ↛ unit_price: by BR4 the price is the one valid **at booking time**; a later price-list change does not change existing lines, so two lines for the same performance and category can have different prices. unit_price is historical fact, not redundancy (same argument as `paid_price` in B2 §5).

Candidate keys: **(booking_id, line_no)** (PK) and **(booking_id, seat_id)** (UNIQUE). Left sides of L1 and L2 are exactly these keys → **BCNF**.

Design note: the first draft also stored `category_code` on the line. But seat_id → section_id → category_code holds in the whole database, so in `booking_line` the FD **seat_id → category_code** would hold with seat_id not a superkey — a BCNF violation (the category would be repeated for every booking of the seat). The column was removed; the category is found through `seat → section`.

### `customer(customer_id, first_name, last_name, email, phone, city, birth_date, registered_at)`
FDs:
- C1: customer_id → all other attributes
- C2: lower(email) → customer_id (one account per e-mail)
- C3: phone → customer_id (when phone is given)

Candidate keys: customer_id, email (case-insensitive), phone (where not NULL). Every determinant is a candidate key → **BCNF**. city ↛ anything, names ↛ anything (several customers share them).

### `payment(payment_id, booking_id, amount, method, reference, paid_at, clerk_id)`
FDs:
- P1: payment_id → booking_id, amount, method, reference, paid_at, clerk_id

booking_id ↛ amount (a booking can be paid in several payments), reference ↛ payment_id (two cash payments have no reference; a voucher number could in theory pay two bookings), clerk_id ↛ anything. Only key: payment_id → **BCNF**.

### `price_list(performance_id, category_code, price)`
FDs:
- R1: performance_id, category_code → price

category_code ↛ price (this is exactly the legacy F6 that no longer holds, see B2 §5), performance_id ↛ price (one price per category). Only key: (performance_id, category_code) → **BCNF**.

### `promo_redemption(booking_id, promo_code_id, discount_pct, redeemed_at)`
FDs:
- D1: booking_id → promo_code_id, discount_pct, redeemed_at

promo_code_id ↛ discount_pct here: `discount_pct` is copied at redemption time (like unit_price, BR4), so a later change of the code's percentage does not change older redemptions. Only key: booking_id → **BCNF**.

### Deliberate exceptions (controlled redundancy)
Three tables repeat a value that can be derived from another column, in order to let a **composite foreign key** check a cross-table rule declaratively (the same trade-off chosen in B3). The repeated value can never disagree with its source, because the FK checks the pair.

| Table | FD that breaks BCNF | Normal form | Why kept / how it stays consistent |
|-------|---------------------|-------------|------------------------------------|
| `performance_seat(performance_id, seat_id, status, held_by_booking_id, status_since)` | held_by_booking_id → performance_id (a booking is for one performance) | 3NF (performance_id is prime) | FK `(held_by_booking_id, performance_id) → booking(booking_id, performance_id)`: a seat can only be held by a booking of the **same** performance. |
| `seat_status_history(…, performance_id, seat_id, booking_id, …)` | none besides the key: a booking can move to another performance (BR7), so booking_id does not determine the performance of an older history row | BCNF (key history_id) | FK `booking_id → booking` alone, so a moved booking keeps its history rows of the old performance; the current status (`performance_seat`) still checks the same-performance rule with its composite FK. The table is insert-only, so no update anomaly can occur. |
| `usher_assignment(performance_id, staff_id, section_id, hall_id, job)` | performance_id → hall_id; section_id → hall_id; ∅ → job | 1NF (hall_id depends on part of the key) | FKs `(performance_id, hall_id)` and `(section_id, hall_id)` force the section into the performance's hall; `(staff_id, job)` forces an usher. Without the helper columns these rules would need a trigger. Updating a performance's hall is blocked while ushers are assigned (NO ACTION), so the copies cannot drift. |

The alternative for all three is to drop the copied column and enforce the rule with a trigger, which would make the tables BCNF but move a structural rule from the declarative schema into procedural code.
