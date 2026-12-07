# Normalization — Part B2 and B3 (S4 Event Ticketing)

## B2 — Legacy export

```
legacy_sales(order_no, order_date, customer_email, customer_name, customer_city,
             performance_code, performance_start, event_code, event_title,
             organizer_name, hall_code, venue_city, seats, category_code,
             list_price, paid_price)
```

Given functional dependencies:

| # | FD |
|---|----|
| F1 | order_no → order_date, customer_email, performance_code |
| F2 | customer_email → customer_name, customer_city |
| F3 | performance_code → performance_start, event_code, hall_code |
| F4 | event_code → event_title, organizer_name |
| F5 | hall_code → venue_city |
| F6 | category_code → list_price |
| F7 | order_no, seat_code → category_code, paid_price |

### 1. Why the table is not in 1NF, and the fix
The column `seats` holds a list of values such as `PAR-C12, PAR-C13, PAR-C14`. A 1NF column must be atomic (one value per field), so one row with several seats violates 1NF. Fix: one row per seat, with the seat in a new atomic column `seat_code`. The old system also kept cancelled orders, so the same seat of the same performance can appear in several rows, which is why the seat alone is not unique but the pair (order_no, seat_code) is.

Relation after 1NF (16 attributes):
`legacy_sales_1nf(order_no, order_date, customer_email, customer_name, customer_city, performance_code, performance_start, event_code, event_title, organizer_name, hall_code, venue_city, seat_code, category_code, list_price, paid_price)`

### 2. Candidate keys (attribute closures)
`order_no` and `seat_code` never appear on the right side of any FD, so every candidate key must contain both. Closure of {order_no, seat_code}:

1. Start: {order_no, seat_code}
2. F1 adds order_date, customer_email, performance_code
3. F7 adds category_code, paid_price
4. F2 (customer_email) adds customer_name, customer_city
5. F3 (performance_code) adds performance_start, event_code, hall_code
6. F4 (event_code) adds event_title, organizer_name
7. F5 (hall_code) adds venue_city
8. F6 (category_code) adds list_price

The closure contains all 16 attributes, so {order_no, seat_code} is a superkey. Removing either attribute loses it (order_no⁺ lacks seat_code, category_code, paid_price; seat_code⁺ = {seat_code}), so it is minimal. Because both attributes must be in every key, it is the **only candidate key**: (order_no, seat_code).

### 3. Step-by-step decomposition

**2NF.** Violating dependency: F1 (and everything that follows from it through F2–F5): `order_no → order_date, customer_email, performance_code, …` — the non-key attributes order_date, customer_email, customer_name, customer_city, performance_code, performance_start, event_code, event_title, organizer_name, hall_code, venue_city depend on only part of the key (order_no). Split:

```
order_header(order_no PK, order_date, customer_email, customer_name, customer_city,
             performance_code, performance_start, event_code, event_title,
             organizer_name, hall_code, venue_city)
order_line_1(order_no PK/FK, seat_code PK, category_code, paid_price, list_price)
```
Both are in 2NF (header has a single-attribute key; in line_1 the non-key attributes depend on the whole key or on category_code).

**3NF.** Violating (transitive) dependencies, with a non-key attribute as determinant:
- F2 in order_header: customer_email → customer_name, customer_city
- F3: performance_code → performance_start, event_code, hall_code
- F4: event_code → event_title, organizer_name
- F5: hall_code → venue_city
- F6 in order_line_1: category_code → list_price

Split along each of them:

```
customer(customer_email PK, customer_name, customer_city)
hall(hall_code PK, venue_city)
event(event_code PK, event_title, organizer_name)
performance(performance_code PK, performance_start, event_code FK, hall_code FK)
category(category_code PK, list_price)
orders(order_no PK, order_date, customer_email FK, performance_code FK)
order_line(order_no PK/FK, seat_code PK, category_code FK, paid_price)
```

**BCNF.** Check each FD against its table: F1 in `orders`, F2 in `customer`, F3 in `performance`, F4 in `event`, F5 in `hall`, F6 in `category`, F7 in `order_line` — in every case the left side is the primary key, i.e. a superkey. No FD violates BCNF, so **no further split is needed: the 3NF result is already in BCNF.**

### 4. Lossless join and dependency preservation

**Lossless (argument with the common attributes).** Every step splits a relation R into R1 and R2 where the common attributes are a key of one part (then R1 ∩ R2 → R1 or R2, so the join is lossless):

| Step | Split | Common attribute | Key of |
|------|-------|------------------|--------|
| 2NF | order_header / order_line_1 | order_no | order_header |
| 3NF-a | customer / rest of header | customer_email | customer |
| 3NF-b | hall / rest | hall_code | hall |
| 3NF-c | event / rest | event_code | event |
| 3NF-d | performance / orders | performance_code | performance |
| 3NF-e | category / order_line | category_code | category |

A chain of lossless binary decompositions is lossless.

**Lossless (EXCEPT ALL check on sample data).** [b2_lossless_check.sql](b2_lossless_check.sql) loads 6 sample rows (including a second order for a seat that is in an earlier order), builds the seven tables, joins them back and runs both directions:
`legacy EXCEPT ALL rejoined` → 0 rows (nothing lost) and `rejoined EXCEPT ALL legacy` → 0 rows (nothing invented); row counts 6 and 6. I ran the script on PostgreSQL 16 and both queries return 0 rows.

**Negative case (the check can fail).** `psql -v negative=1 -f docs/b2_lossless_check.sql` builds the same seven tables, then changes one field of one source row (order 1005, seat PAR-A01: `paid_price` 150.00 → 120.00) and runs the unchanged checks. Result ([b2_negative_case.txt](b2_negative_case.txt)): `ERROR: B2 lossless check FAILED: 1 lost rows, 1 spurious rows, 6 original rows vs 6 rejoined rows`, exit code 3. The DETAIL line gives the direction of each difference: **LOST** is the changed source row (paid_price 120.00), which the join no longer produces; **SPURIOUS** is the old row (paid_price 150.00), which the join still produces from `order_line`. The row counts stay equal (6 vs 6), so a count comparison alone would not have found the difference — the two EXCEPT ALL directions are needed.

**Dependency-preserving.** Each of F1–F7 lies completely inside one final table (F1 → orders, F2 → customer, F3 → performance, F4 → event, F5 → hall, F6 → category, F7 → order_line), so each FD can be enforced by that table's primary key. All dependencies are preserved.

### 5. Extra question: why `category_code → list_price` no longer holds, and why `paid_price` is stored on every ticket
In the legacy system every category had one fixed price for the whole season, so F6 was true. In the new schema a price belongs to a **performance and a ticket category** (price list, M:N with attribute price): the same category (e.g. CAT1) can cost 450 TRY for one performance and 600 TRY for another. So the real dependency is (performance, category_code) → price, and `category_code` alone no longer determines the price.

`paid_price` still has to be stored on each ticket (booking line) even though the price could be looked up in the price list:
- **BR4:** a booking line stores the price at booking time, and later changes to the price list must never change existing bookings. A lookup would return today's price, not the price the customer paid. Price-list changes are even audited (BR11), which shows that they happen.
- **BR5/BR9:** with a promo code the discount is applied to the booking, and the totals, payments and refunds must match what was actually charged; the discount percentage and validity of a code can change later too. So the price actually charged cannot be recomputed from the current price list alone.

The stored price is therefore not redundancy: it is historical fact, not derivable from current data.

---

## B3 — 3NF but not BCNF

```
usher_assignment(performance_code, section_code, usher_id)
```
Rules: for a given performance and section there is exactly one usher, and each usher always works in the same section.

### Functional dependencies
- G1: (performance_code, section_code) → usher_id
- G2: usher_id → section_code

### Candidate keys
- Closure of {performance_code, section_code}: G1 gives usher_id → all attributes. Superkey; minimal (neither attribute alone determines usher_id) → **key K1 = (performance_code, section_code)**.
- Closure of {performance_code, usher_id}: G2 gives section_code → all attributes. Superkey; minimal (usher_id⁺ = {usher_id, section_code}, performance_code⁺ = {performance_code}) → **key K2 = (performance_code, usher_id)**.
- No other key: performance_code is on no right side, so it must be in every key; with it, section_code or usher_id are the only possible partners (the third attribute is derived from them).

Prime attributes: performance_code, section_code, usher_id (all three are in some key).

### In 3NF
For every FD X → A, either X is a superkey or A is prime. G1: left side is a key. G2: usher_id is not a superkey, but the right side `section_code` is a **prime attribute** (part of K1). So 3NF holds.

### Not in BCNF
BCNF needs every left side to be a superkey. G2's left side usher_id is not a superkey (usher_id⁺ = {usher_id, section_code} lacks performance_code), so G2 violates BCNF. It also causes redundancy: the pair (usher, section) is repeated for every performance of that usher.

### Decomposition to BCNF
```
usher_section(usher_id PK, section_code)             -- G2
usher_performance(performance_code, usher_id)        -- PK (performance_code, usher_id), FK usher_id → usher_section
```
Lossless: the common attribute usher_id is a key of usher_section.

### The FD that is no longer enforceable inside one table
G1: **(performance_code, section_code) → usher_id** (one usher per performance and section) needs `performance_code` from usher_performance and `section_code` from usher_section, so no single table contains both sides — the decomposition is not dependency-preserving. In the new tables nothing stops two ushers of the same section from being assigned to the same performance.

### What I would do about it
Enforce G1 across tables with a trigger on usher_performance (before insert/update: join to usher_section and reject the row if another usher of the same section is already assigned to this performance, raising an exception that names the performance, section and ushers). Alternative without a trigger: keep a single table `usher_assignment(performance_code, section_code, usher_id)` with `PRIMARY KEY (performance_code, section_code)` (G1) and a composite foreign key `(usher_id, section_code) → usher_section(usher_id, section_code)` (G2, with `UNIQUE (usher_id, section_code)` there); this table stays in 3NF (not BCNF) but both rules are enforced declaratively. I would choose this second variant for the real schema and accept the small redundancy.
