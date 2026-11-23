# Requirements Document — Event Ticketing

## 1. Purpose
A PostgreSQL database for an event ticketing platform. It stores venues, events, ticket types and prices, customers, orders and payments, and supports selling tickets without overselling.

## 2. Users
- **Customer**: browses events, buys tickets.
- **Administrator**: creates venues, events and ticket types; monitors sales.

## 3. Main entities
| Entity | Description | Key attributes |
|--------|-------------|----------------|
| Customer | A person who buys tickets | name, email (unique), phone |
| Venue | A place where events are held | name, address, city, capacity |
| Event | A scheduled event at one venue | title, description, start/end time, status |
| Ticket type | A category of ticket for one event (e.g. Standard, VIP) | name, price, quantity available |
| Order | A purchase made by one customer | order date, status, total amount |
| Order item | One ticket type and quantity inside an order | quantity, unit price |
| Payment | A payment attempt for an order | method, amount, status, paid at |

## 4. Relationships
- A venue hosts many events; an event takes place at exactly one venue.
- An event offers one or more ticket types; a ticket type belongs to one event.
- A customer places many orders; an order belongs to one customer.
- An order contains one or more order items; each order item refers to one ticket type.
- An order can have many payments (e.g. a failed attempt then a successful one); a payment belongs to one order.

## 5. Functional requirements
1. Register customers with a unique email.
2. Create venues and events; each event is linked to one venue.
3. Define ticket types with price and available quantity for each event.
4. Let a customer place an order with one or more ticket types.
5. Record payments for orders and track their status.
6. Cancel orders and release the tickets back to availability.
7. Report ticket sales per event, per venue and per customer.

## 6. Business rules
- Email addresses are unique per customer.
- A ticket type's sold quantity can never exceed its available quantity.
- The total tickets available across an event's ticket types cannot exceed the venue capacity.
- An event's end time is after its start time.
- Prices and quantities are never negative; order item quantity is at least 1.
- An order is "paid" only when the sum of successful payments equals its total.
- Order status: `pending`, `paid`, `cancelled`. Event status: `scheduled`, `cancelled`, `completed`.

## 7. Non-functional requirements
- Data integrity through primary keys, foreign keys, CHECK and UNIQUE constraints.
- Queries on events by date and orders by customer should be fast (indexes in later milestones).

## 8. Assumptions
- Tickets are general admission (no seat selection) in this version.
- One currency is used.
