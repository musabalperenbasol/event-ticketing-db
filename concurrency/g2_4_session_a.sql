-- g2_4_session_a.sql   G2.4 write skew on a promo code (BR5), session A
-- Run with: concurrency/run_experiment.sh 4   (session B: g2_4_session_b.sql)
--
-- A promo code may be redeemed max_redemptions = 2 times; one use is left.
-- Two HELD bookings redeem it at the same time. Each session counts the
-- existing redemption ROWS (the schema has no counter column: a counter
-- would turn this into a lost update, G2.1), sees 1 use left and inserts
-- its own row. The two transactions write DIFFERENT rows, so no row lock
-- ever makes one wait for the other.
--   Part 1  READ COMMITTED (code LASTRC): both commit -> 3 uses of 2, BR5 broken
--   Part 2  REPEATABLE READ (LASTRR): both commit as well -> BR5 broken.
--           Snapshot isolation only stops two writers of the SAME row; here
--           each one reads rows the other one is about to insert.
--   Part 3  SERIALIZABLE (LASTSER): PostgreSQL tracks what each transaction
--           read (SIREAD predicate locks) and sees the cycle of read/write
--           dependencies: the second COMMIT fails (SQLSTATE 40001). The retry
--           reads 0 uses left and gives up.
--   Part 4  the real schema (LASTFIX): trigger 7 locks the promo_code row
--           (SELECT ... FOR UPDATE) before counting, so the second session
--           waits, then counts 2 and is rejected with the BR5 message.
-- Parts 1-3 play the application without trigger 7, so they switch the
-- triggers off (session_replication_role = replica) and copy discount_pct
-- themselves; part 4 switches them on. Times are seconds after T0.

\set ON_ERROR_STOP 0
\if :{?t0}
\else
\echo 'start with -v t0=<common start, Unix seconds>: see concurrency/run_experiment.sh'
\quit
\endif
\setenv T0 :t0
SET search_path = ticket;
SELECT max(booking_id) FILTER (WHERE booking_code = 'B-990925') AS bk1,
       max(booking_id) FILTER (WHERE booking_code = 'B-990927') AS bk2,
       max(booking_id) FILTER (WHERE booking_code = 'B-990929') AS bk3,
       max(booking_id) FILTER (WHERE booking_code = 'B-990917') AS bk4
FROM booking \gset
-- uses left of a code, counted from the redemption rows
\set uses_left 'SELECT pc.code, pc.max_redemptions, count(r.booking_id) AS used, pc.max_redemptions - count(r.booking_id) AS uses_left FROM promo_code pc LEFT JOIN promo_redemption r ON r.promo_code_id = pc.promo_code_id WHERE pc.code = '
\set ECHO queries
\set VERBOSITY default

\echo '=== Part 1: READ COMMITTED -> both redeem the last use'
SET session_replication_role = replica;
\! concurrency/wait_until.sh 1 A
BEGIN;
:uses_left 'LASTRC' GROUP BY pc.promo_code_id;
\! concurrency/wait_until.sh 2 A
INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct)
SELECT :bk1, promo_code_id, discount_pct FROM promo_code WHERE code = 'LASTRC';
\! concurrency/wait_until.sh 3 A
COMMIT;
\! concurrency/wait_until.sh 4.5 A
:uses_left 'LASTRC' GROUP BY pc.promo_code_id;
\echo 'used 3 > max_redemptions 2: BR5 is broken'

\echo '=== Part 2: REPEATABLE READ -> still both redeem the last use'
\! concurrency/wait_until.sh 6 A
BEGIN ISOLATION LEVEL REPEATABLE READ;
:uses_left 'LASTRR' GROUP BY pc.promo_code_id;
\! concurrency/wait_until.sh 7 A
INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct)
SELECT :bk2, promo_code_id, discount_pct FROM promo_code WHERE code = 'LASTRR';
\! concurrency/wait_until.sh 8 A
COMMIT;
\! concurrency/wait_until.sh 9.5 A
:uses_left 'LASTRR' GROUP BY pc.promo_code_id;
\echo 'used 3 > max_redemptions 2: REPEATABLE READ does not prevent write skew'

\echo '=== Part 3: SERIALIZABLE -> one of the two transactions is aborted'
\! concurrency/wait_until.sh 11 A
BEGIN ISOLATION LEVEL SERIALIZABLE;
:uses_left 'LASTSER' GROUP BY pc.promo_code_id;
\! concurrency/wait_until.sh 12 A
INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct)
SELECT :bk3, promo_code_id, discount_pct FROM promo_code WHERE code = 'LASTSER';
\! concurrency/wait_until.sh 13 A
COMMIT;
\! concurrency/wait_until.sh 15 A
:uses_left 'LASTSER' GROUP BY pc.promo_code_id;
\echo 'used 2 = max_redemptions 2: BR5 holds'

\echo '=== Part 4: the real schema, trigger 7 locks the promo code row'
\! concurrency/wait_until.sh 16 A
SET session_replication_role = origin;
BEGIN;
INSERT INTO promo_redemption (booking_id, promo_code_id)
SELECT :bk4, promo_code_id FROM promo_code WHERE code = 'LASTFIX';
\! concurrency/wait_until.sh 18 A
COMMIT;
\! concurrency/wait_until.sh 20 A
:uses_left 'LASTFIX' GROUP BY pc.promo_code_id;
