-- Part B2 step 4: lossless-join check with EXCEPT ALL in both directions.
-- Run in an empty scratch schema:  psql -d <db> -f docs/b2_lossless_check.sql
-- Expected: every check query returns 0 rows and the script ends with
-- "B2 lossless check PASSED" and exit code 0. If any difference is found,
-- the final DO block raises an error and psql exits with a non-zero code (3).
--
-- Negative case (shows that the check really detects a difference):
--   psql -d <db> -v negative=1 -f docs/b2_lossless_check.sql
-- After the seven tables are built, one field of one source row is changed
-- (paid_price of order 1005, seat PAR-A01: 150.00 -> 120.00). The standard
-- checks then run unchanged and must report 1 lost row (the changed source
-- row, not produced by the join) and 1 spurious row (the old row, still
-- produced by the join), and psql must exit with code 3.
-- Recorded output: docs/b2_negative_case.txt

\set ON_ERROR_STOP on

DROP SCHEMA IF EXISTS b2 CASCADE;
CREATE SCHEMA b2;
SET search_path = b2;

-- Legacy export after the 1NF step: one row per seat (seat_code). Key: (order_no, seat_code).
-- Note order 1003: same seat of the same performance as order 1001, which was cancelled.
CREATE TABLE legacy_sales_1nf (
  order_no int, order_date date, customer_email text, customer_name text, customer_city text,
  performance_code text, performance_start timestamp, event_code text, event_title text,
  organizer_name text, hall_code text, venue_city text,
  seat_code text, category_code text, list_price numeric(8,2), paid_price numeric(8,2),
  PRIMARY KEY (order_no, seat_code)
);
INSERT INTO legacy_sales_1nf VALUES
 (1001,'2026-03-02','ayse.kaya@example.com','Ayşe Kaya','Istanbul','P-0101','2026-04-10 20:00','E-01','Rock Night','Sahne Prodüksiyon','H-IST1','Istanbul','PAR-C12','CAT1',450.00,450.00),
 (1001,'2026-03-02','ayse.kaya@example.com','Ayşe Kaya','Istanbul','P-0101','2026-04-10 20:00','E-01','Rock Night','Sahne Prodüksiyon','H-IST1','Istanbul','PAR-C13','CAT1',450.00,450.00),
 (1002,'2026-03-03','mehmet.demir@example.com','Mehmet Demir','Ankara','P-0101','2026-04-10 20:00','E-01','Rock Night','Sahne Prodüksiyon','H-IST1','Istanbul','BAL-A01','VIP',900.00,900.00),
 (1003,'2026-03-05','can.yildiz@example.com','Can Yıldız','Izmir','P-0101','2026-04-10 20:00','E-01','Rock Night','Sahne Prodüksiyon','H-IST1','Istanbul','PAR-C12','CAT1',450.00,450.00),
 (1004,'2026-03-07','ayse.kaya@example.com','Ayşe Kaya','Istanbul','P-0202','2026-05-01 19:30','E-02','Hamlet','Tiyatro Yapım','H-ANK1','Ankara','PAR-D05','CAT2',300.00,300.00),
 (1005,'2026-03-08','zeynep.arslan@example.com','Zeynep Arslan','Bursa','P-0303','2026-05-15 21:00','E-03','Summer Film Night','Film Dağıtım','H-BUR1','Bursa','PAR-A01','CAT3',150.00,150.00);

-- Final decomposition (3NF = BCNF)
CREATE TABLE customer    AS SELECT DISTINCT customer_email, customer_name, customer_city FROM legacy_sales_1nf;
CREATE TABLE hall        AS SELECT DISTINCT hall_code, venue_city FROM legacy_sales_1nf;
CREATE TABLE event       AS SELECT DISTINCT event_code, event_title, organizer_name FROM legacy_sales_1nf;
CREATE TABLE performance AS SELECT DISTINCT performance_code, performance_start, event_code, hall_code FROM legacy_sales_1nf;
CREATE TABLE category    AS SELECT DISTINCT category_code, list_price FROM legacy_sales_1nf;
CREATE TABLE orders      AS SELECT DISTINCT order_no, order_date, customer_email, performance_code FROM legacy_sales_1nf;
CREATE TABLE order_line  AS SELECT order_no, seat_code, category_code, paid_price FROM legacy_sales_1nf;

-- Negative case only: temporarily change one field of one source row.
\if :{?negative}
UPDATE legacy_sales_1nf SET paid_price = 120.00
WHERE order_no = 1005 AND seat_code = 'PAR-A01';
\echo 'NEGATIVE CASE: legacy_sales_1nf (1005, PAR-A01) paid_price changed 150.00 -> 120.00'
\endif

-- Natural join of all seven tables, in the legacy column order
CREATE VIEW rejoined AS
SELECT o.order_no, o.order_date, o.customer_email, c.customer_name, c.customer_city,
       o.performance_code, p.performance_start, p.event_code, e.event_title, e.organizer_name,
       p.hall_code, h.venue_city, l.seat_code, l.category_code, k.list_price, l.paid_price
FROM orders o
JOIN customer    c ON c.customer_email  = o.customer_email
JOIN performance p ON p.performance_code = o.performance_code
JOIN event       e ON e.event_code       = p.event_code
JOIN hall        h ON h.hall_code        = p.hall_code
JOIN order_line  l ON l.order_no         = o.order_no
JOIN category    k ON k.category_code    = l.category_code;

-- Check 1: rows in the original that are missing after the join (lost rows)
SELECT * FROM legacy_sales_1nf EXCEPT ALL SELECT * FROM rejoined;
-- Check 2: rows in the join that were not in the original (spurious rows)
SELECT * FROM rejoined EXCEPT ALL SELECT * FROM legacy_sales_1nf;

-- Sanity: row counts must be equal
SELECT (SELECT count(*) FROM legacy_sales_1nf) AS original_rows, (SELECT count(*) FROM rejoined) AS rejoined_rows;

-- Verification step: turn the checks above into a pass/fail result.
-- Any lost row, spurious row or count mismatch raises an error, so psql
-- (with ON_ERROR_STOP) stops and exits with a non-zero code.
DO $$
DECLARE
  lost      bigint;
  spurious  bigint;
  n_orig    bigint;
  n_join    bigint;
  diff      text;
BEGIN
  SELECT count(*) INTO lost
  FROM (SELECT * FROM b2.legacy_sales_1nf EXCEPT ALL SELECT * FROM b2.rejoined) d;
  SELECT count(*) INTO spurious
  FROM (SELECT * FROM b2.rejoined EXCEPT ALL SELECT * FROM b2.legacy_sales_1nf) d;
  SELECT count(*) INTO n_orig FROM b2.legacy_sales_1nf;
  SELECT count(*) INTO n_join FROM b2.rejoined;

  IF lost > 0 OR spurious > 0 OR n_orig <> n_join THEN
    -- List every differing row with its direction:
    --   LOST     = in the original, missing from the join
    --   SPURIOUS = produced by the join, not in the original
    SELECT string_agg(dir || ' ' || r, E'\n' ORDER BY dir, r) INTO diff
    FROM (SELECT 'LOST' AS dir, d::text AS r
          FROM (SELECT * FROM b2.legacy_sales_1nf EXCEPT ALL SELECT * FROM b2.rejoined) d
          UNION ALL
          SELECT 'SPURIOUS', d::text
          FROM (SELECT * FROM b2.rejoined EXCEPT ALL SELECT * FROM b2.legacy_sales_1nf) d) x;

    RAISE EXCEPTION 'B2 lossless check FAILED: % lost rows, % spurious rows, % original rows vs % rejoined rows',
      lost, spurious, n_orig, n_join
      USING DETAIL = coalesce(diff, 'no differing rows, only the row counts differ');
  END IF;

  RAISE NOTICE 'B2 lossless check PASSED: % rows, 0 lost, 0 spurious', n_orig;
END
$$;
