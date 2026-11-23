# Normalization (Parts B2 and B3)

> Draft. Match the headings and format to the B2/B3 wording in the assignment.

## Starting point: one flat "sales sheet"

```
SALES(order_id, order_date, customer_id, customer_name, customer_email,
      {ticket_type_id, ticket_type_name, unit_price, quantity,
       event_id, event_title, event_start, venue_id, venue_name, venue_city})
```
The braces are a repeating group: one order has several ticket lines.

## Functional dependencies
- order_id → order_date, customer_id
- customer_id → customer_name, customer_email
- ticket_type_id → ticket_type_name, unit_price, event_id
- event_id → event_title, event_start, venue_id
- venue_id → venue_name, venue_city
- (order_id, ticket_type_id) → quantity

## 1NF — remove the repeating group
One row per order line. Primary key: (order_id, ticket_type_id).

```
ORDER_LINE(order_id, ticket_type_id, order_date, customer_id, customer_name, customer_email,
           ticket_type_name, unit_price, quantity, event_id, event_title, event_start,
           venue_id, venue_name, venue_city)
```

## 2NF — remove partial dependencies
Several attributes depend on only part of the key (order_id alone, or ticket_type_id alone). Split them out:

```
ORDERS(order_id PK, order_date, customer_id, customer_name, customer_email)
TICKET_TYPES(ticket_type_id PK, ticket_type_name, unit_price, event_id, event_title,
             event_start, venue_id, venue_name, venue_city)
ORDER_ITEMS(order_id PK/FK, ticket_type_id PK/FK, quantity)
```

## 3NF — remove transitive dependencies
Non-key attributes still determine other non-key attributes:
- customer_id → customer_name, customer_email (inside ORDERS)
- event_id → event_title, event_start, venue_id and venue_id → venue_name, venue_city (inside TICKET_TYPES)

Split them out:

```
CUSTOMERS(customer_id PK, full_name, email)
ORDERS(order_id PK, order_date, customer_id FK)
VENUES(venue_id PK, name, city)
EVENTS(event_id PK, title, start_time, venue_id FK)
TICKET_TYPES(ticket_type_id PK, name, price, event_id FK)
ORDER_ITEMS(order_id PK/FK, ticket_type_id PK/FK, quantity)
```
Every non-key attribute now depends on "the key, the whole key, and nothing but the key".

## Result vs. ER diagram v1
The ER diagram adds attributes that are not part of the flat sheet (phone, capacity, address, status, total_amount, unit_price snapshot in ORDER_ITEMS) and the PAYMENTS table. PAYMENTS already has its own key (payment_id) and depends only on it, so it is in 3NF from the start. `unit_price` in ORDER_ITEMS is a deliberate price snapshot at purchase time (the price can change later), not a redundant copy.
