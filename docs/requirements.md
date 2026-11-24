# Requirements Document — S4 Event Ticketing (Ladin Tickets), schema `ticket`

## 1. Purpose
Ladin Tickets sells tickets for concerts, theatre plays and film screenings at its own and partner venues in six cities (Istanbul, Ankara, Izmir, Bursa, Antalya, Eskişehir), online and at box offices. The database stores venues with their halls, sections and seats, organizers and their contracts, events and performances with price lists, seat status and its history, customers, bookings, promo codes, payments and refunds, check-ins and staff.

## 2. Actors and their main tasks

| Actor | Main tasks |
|-------|-----------|
| Customer (online, external) | Browses performances and the seat map, holds seats, confirms a booking, pays, uses a promo code, cancels or asks for a refund. |
| Box-office clerk | Records a sale for a customer at the box office: holds seats, confirms the booking, takes payment, cancels a booking, moves a booking to another performance of the same event. |
| Door staff | Checks tickets in at the entrance (each ticket only once) and sees who is booked for the performance. |
| Event planner | Creates and maintains events and their performances (hall, start/end time), sets price lists, blocks seats, assigns ushers to sections for each performance. |
| Finance officer | Reads organizers' contract terms (commission rate, yearly fee), follows payments, refunds and booking balances, reads sales reports. |
| Marketing officer | Creates and manages promo codes (discount %, validity period, maximum redemptions) and follows their use and sales trends. |
| Administrator | Manages venues, halls, sections, seats, staff, users and roles; has full access to all data, including contract terms. |

(An auditor role also exists in the later security part: read-only access to everything, including the audit log.)

## 3. Main data (entities)
Venue, Hall, Section, Seat, Ticket category, Organizer, Event (Concert / Theatre play / Film screening), Performance, Price list (performance × ticket category), Performance seat status (current status of each seat per performance), Seat status history, Customer, Staff, Booking, Booking line, Promo code, Promo redemption, Payment, Refund, Check-in, Usher assignment (staff × performance with section), Audit log. Attributes, keys and cardinalities are in [er-notes.md](er-notes.md) and `ER.pdf`.

## 4. Business rules and where they will be enforced

The database must enforce BR1–BR12. "Where" is the planned mechanism, to be finalized with the schema in Milestone 2 and the Final.

| # | Rule (short) | Planned enforcement |
|---|--------------|--------------------|
| BR1 | A seat has exactly one current status per performance; never held or sold twice; `seats_remaining` never negative. | PRIMARY KEY (performance_id, seat_id) on the current-status table; CHECK (`seats_remaining` >= 0); trigger 1 on `seat_status_history`. |
| BR2 | Confirm a booking only with ≥ 1 line, hold ≤ 10 minutes old, every seat currently HELD by this booking; confirmation turns the seats SOLD. | Procedure `confirm_booking` (checks, then updates in one transaction); `hold_started_at` on booking; `held_by_booking_id` on the status table. |
| BR3 | Booking status moves only HELD → CONFIRMED → CHECKED_IN; EXPIRED only from HELD; CANCELLED only from HELD or CONFIRMED (both release the seats); a ticket is checked in at most once, only for CONFIRMED/CHECKED_IN; first check-in moves the booking to CHECKED_IN. | Enum/CHECK on status; trigger 2 (before booking status update); `check_in` primary key (booking_id, line_no); procedure `check_in_ticket`. |
| BR4 | A booking line stores the price at booking time; later price-list changes never change existing bookings. | `booking_line.unit_price` NOT NULL, filled by trigger 3 on insert; no view or formula recomputes it. |
| BR5 | A promo code is redeemable only inside its validity period, at most `max_redemptions` times (counted over redemption rows); a booking uses at most one code. | CHECK (valid_from < valid_to, max_redemptions > 0); UNIQUE (booking_id) on `promo_redemption`; check in procedure/trigger; concurrency control (write-skew experiment). |
| BR6 | Every seat status change is a history row; the current status equals the latest history row; `seats_remaining` equals the number of AVAILABLE seats. | Insert-only `seat_status_history` (UPDATE/DELETE revoked); trigger 1 updates the current status and `seats_remaining`; view `v_seat_availability` for checks. |
| BR7 | Moving a confirmed booking to another performance of the same event: new seat of the same category for each line, all new seats SOLD, all old seats AVAILABLE, all or nothing; prices unchanged. | Procedure `move_booking` in one transaction (error → rollback). |
| BR8 | A booking can be refunded in several parts; total refunded never exceeds total paid. | Trigger/procedure on `refund` insert comparing to the sum of payments. |
| BR9 | Booking total = (sum of line prices − promo discount + service fee of 10.00 TRY per ticket) + 20 % VAT; payments never exceed the total. | Function `booking_total`; trigger 3 keeps the stored total up to date; check on payment insert; NUMERIC(12,2) types. |
| BR10 | Venue, hall, seat, event, customer, promo code referenced by performances or bookings cannot be deleted; deleting a performance without bookings deletes its price list, seat statuses and history. | Foreign keys with ON DELETE RESTRICT; ON DELETE CASCADE from price list, seat status and history to performance. |
| BR11 | Changes to price-list prices and to organizers' contract terms go to an audit log with old value, new value, user and time. | Trigger 4 writing `audit_log` (jsonb old/new, `current_user`, `now()`). |
| BR12 | Only finance officers and administrators can read organizers' commission rate and contract fee. | Column-level privileges (REVOKE on those columns) and view `v_organizer_directory` for everyone else. |

## 5. Functional requirements (summary)
1. Maintain venues → halls → sections → seats; each section belongs to one ticket category (VIP, CAT1, CAT2, CAT3).
2. Maintain organizers with their contract terms (confidential).
3. Maintain events of three kinds (concert, theatre play, film screening) and their performances in one hall with a start and an end time.
4. Keep one price per ticket category for every performance, and know the current status of each seat of each performance (AVAILABLE, HELD, SOLD, BLOCKED) plus the full status history.
5. Let customers or box-office clerks create a booking (10-minute hold), confirm it, add promo codes, pay it in one or more payments (card, cash, gift voucher), cancel it and refund it in parts.
6. Check tickets in at the entrance, once per ticket.
7. Manage staff (venue or head office, supervisor) and assign ushers to sections for each performance.
8. Produce reports: sales per event/month/venue, seat availability, open bookings, booking balances, organizer directory.

## 6. Assumptions added to the scenario
1. Every booking has a customer record. A walk-in customer at the box office is registered by the clerk. `booking.clerk_id` is empty for online bookings.
2. One booking is for exactly one performance; a booking can have no line yet while it is being built, so a booking row exists before its first line.
3. A hall belongs to one venue and has at least one section; a section has at least one seat; each seat belongs to exactly one section.
4. A booking line is identified by its booking and a line number; a seat is identified by its section plus row and number (weak entities).
5. The "current status" of a seat is stored per performance (a seat can be SOLD for one performance and AVAILABLE for another).
6. A gift voucher is only a payment method (no voucher table). Money values are in TRY; VAT is 20 %; the service fee is 10.00 TRY per ticket.
7. Event kinds are disjoint and every event is exactly one of the three kinds.
8. Staff with no venue work at the head office; the head of the company has no supervisor.
9. Organizer contract terms (commission rate, yearly fee) are stored as columns of the organizer.
10. Check-in is recorded per ticket (booking line), with the gate and the door staff member.
