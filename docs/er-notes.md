# ER diagram v1 — notes

Diagram: [ER.pdf](ER.pdf) / [ER.png](ER.png) (source: `ER.dot`, drawn with Graphviz).
Notation: next to an entity, **(min,max)** = how many related rows each instance of that entity has. Min 1 = total participation, min 0 = partial. Underlined = primary key.

## Entity types (23)
Organizer, Venue, Hall, Section, **Seat (weak)**, Ticket category, Event, Concert, Theatre play, Film screening, Performance, Performance seat (current status), Seat status history, Customer, Staff, Booking, **Booking line (weak)**, Promo code, Promo redemption, Payment, Refund, Check-in, Audit log.

## Required modelling cases
| Case | Where in the diagram |
|------|----------------------|
| Weak entity | **Seat**: identified inside its section by (row, number), owner = Section. **Booking line**: identified by (booking, line number), owner = Booking. Both use identifying relationships (thick lines). |
| M:N with attributes | **PRICE_LIST** between Performance and Ticket category (attribute: price). **USHER_ASSIGNMENT** between Staff and Performance (attribute: section). |
| Recursive | **Staff — supervisor**: a staff member has at most one supervisor, and supervises 0..N staff. |
| Specialization | Event → Concert / Theatre play / Film screening (disjoint, total). |

## Specialization decision (supertype with subtypes vs. one table)
**Chosen: supertype `event` with one subtype table per kind** (`concert`, `theatre_play`, `film_screening`, each keyed by `event_id`).

Reasons: each kind has its own mandatory attributes (artist/genre; playwright/director/age limit; film title/language/subtitled flag). With subtypes they can be `NOT NULL` directly. Subtype-only columns do not pollute `event`, and queries across all events (counting performances, revenue, price lists) only use the supertype.

Alternative: **one table with nullable columns.** Simpler queries for subtype data (no joins), but about 7 columns would be NULL for each row, "an event of kind X must have columns A, B, C filled and columns D–G empty" needs a long CHECK per kind, and a new kind means altering the main table. Cost of my choice: one extra join (or insert into two tables) when subtype details are needed.

## Relationships with cardinality and participation
Format: A (min,max) — relationship — (min,max) B. The pair next to an entity applies to that entity.

| Relationship | A | B | Note |
|--------------|---|---|------|
| Venue has Hall | Venue (1,N) | Hall (1,1) | |
| Hall divided into Section | Hall (1,N) | Section (1,1) | |
| Ticket category classifies Section | Category (0,N) | Section (1,1) | every section has a category |
| Section contains Seat | Section (1,N) | Seat (1,1) | identifying |
| Organizer puts on Event | Organizer (0,N) | Event (1,1) | |
| Event has Performance | Event (0,N) | Performance (1,1) | an event may exist before its performances are scheduled (assumption) |
| Hall hosts Performance | Hall (0,N) | Performance (1,1) | |
| Performance — PRICE_LIST — Ticket category | Performance (1,N) | Category (0,N) | M:N, attribute price |
| Performance has status rows (Performance seat) | Performance (1,N) | Perf. seat (1,1) | one row per seat of the hall |
| Seat has status in Performance seat | Seat (0,N) | Perf. seat (1,1) | |
| Performance seat logged in Seat status history | Perf. seat (1,N) | History (1,1) | every change is a row (BR6) |
| Customer makes Booking | Customer (0,N) | Booking (1,1) | |
| Staff records Booking (clerk) | Staff (0,N) | Booking (0,1) | empty for online bookings |
| Performance booked for Booking | Performance (0,N) | Booking (1,1) | |
| Booking consists of Booking line | Booking (0,N) | Line (1,1) | identifying; a booking may exist before its first line |
| Seat reserved by Booking line | Seat (0,N) | Line (1,1) | one line = one seat |
| Booking uses Promo redemption | Booking (0,1) | Redemption (1,1) | at most one code per booking (BR5) |
| Promo code redeemed as Redemption | Promo (0,N) | Redemption (1,1) | |
| Booking paid by Payment | Booking (0,N) | Payment (1,1) | |
| Booking refunded by Refund | Booking (0,N) | Refund (1,1) | |
| Booking line checked in as Check-in | Line (0,1) | Check-in (1,1) | once per ticket (BR3) |
| Staff performs Check-in (door staff) | Staff (0,N) | Check-in (1,1) | |
| Venue — Staff (works at) | Venue (0,N) | Staff (0,1) | empty = head office |
| Staff — USHER_ASSIGNMENT — Performance | Staff (0,N) | Performance (0,N) | M:N, attribute section |
| Staff supervises Staff | Supervisor (0,N) | Subordinate (0,1) | recursive |
| Event ISA Concert / Play / Screening | Event (0,1 each) | Subtype (1,1) | disjoint, total |

`audit_log` has no relationships (generic log of price-list and contract changes, BR11).

## Known limitations of v1
- Performance seat status and booking are linked through `booking_id` columns, not through the diagram; the exact FK layout is decided in Milestone 2.
- Payments by gift voucher are a payment method only (no voucher entity).
