# ER Diagram v1

Rendered automatically by GitHub (Mermaid). Export a PNG as `er-diagram-v1.png` if the course wants an image.

```mermaid
erDiagram
    CUSTOMERS ||--o{ ORDERS : places
    ORDERS ||--|{ ORDER_ITEMS : contains
    TICKET_TYPES ||--o{ ORDER_ITEMS : "sold in"
    EVENTS ||--|{ TICKET_TYPES : offers
    VENUES ||--o{ EVENTS : hosts
    ORDERS ||--o{ PAYMENTS : "paid by"

    CUSTOMERS {
        int customer_id PK
        varchar full_name
        varchar email UK
        varchar phone
        timestamp created_at
    }
    VENUES {
        int venue_id PK
        varchar name
        varchar address
        varchar city
        int capacity
    }
    EVENTS {
        int event_id PK
        int venue_id FK
        varchar title
        text description
        timestamp start_time
        timestamp end_time
        varchar status
    }
    TICKET_TYPES {
        int ticket_type_id PK
        int event_id FK
        varchar name
        numeric price
        int quantity_available
    }
    ORDERS {
        int order_id PK
        int customer_id FK
        timestamp order_date
        varchar status
        numeric total_amount
    }
    ORDER_ITEMS {
        int order_id PK, FK
        int ticket_type_id PK, FK
        int quantity
        numeric unit_price
    }
    PAYMENTS {
        int payment_id PK
        int order_id FK
        varchar method
        numeric amount
        varchar status
        timestamp paid_at
    }
```

## Cardinalities
- Venue 1 — N Event
- Event 1 — N Ticket type
- Customer 1 — N Order
- Order 1 — N Order item, Ticket type 1 — N Order item (so Order and Ticket type are M:N through ORDER_ITEMS)
- Order 1 — N Payment
