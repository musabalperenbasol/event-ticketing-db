-- g2_4_session_b.sql   G2.4 write skew on a promo code (BR5), session B
-- Run with: concurrency/run_experiment.sh 4   (session A: g2_4_session_a.sql,
-- which explains the four parts). Times are seconds after T0.

\set ON_ERROR_STOP 0
\if :{?t0}
\else
\echo 'start with -v t0=<common start, Unix seconds>: see concurrency/run_experiment.sh'
\quit
\endif
\setenv T0 :t0
SET search_path = ticket;
SELECT max(booking_id) FILTER (WHERE booking_code = 'B-990926') AS bk1,
       max(booking_id) FILTER (WHERE booking_code = 'B-990928') AS bk2,
       max(booking_id) FILTER (WHERE booking_code = 'B-990930') AS bk3,
       max(booking_id) FILTER (WHERE booking_code = 'B-990918') AS bk4
FROM booking \gset
\set uses_left 'SELECT pc.code, pc.max_redemptions, count(r.booking_id) AS used, pc.max_redemptions - count(r.booking_id) AS uses_left FROM promo_code pc LEFT JOIN promo_redemption r ON r.promo_code_id = pc.promo_code_id WHERE pc.code = '
\set ECHO queries
\set VERBOSITY default

\echo '=== Part 1: READ COMMITTED -> both redeem the last use'
SET session_replication_role = replica;
\! concurrency/wait_until.sh 1.5 B
BEGIN;
:uses_left 'LASTRC' GROUP BY pc.promo_code_id;
\! concurrency/wait_until.sh 2.5 B
INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct)
SELECT :bk1, promo_code_id, discount_pct FROM promo_code WHERE code = 'LASTRC';
\! concurrency/wait_until.sh 3.5 B
COMMIT;

\echo '=== Part 2: REPEATABLE READ -> still both redeem the last use'
\! concurrency/wait_until.sh 6.5 B
BEGIN ISOLATION LEVEL REPEATABLE READ;
:uses_left 'LASTRR' GROUP BY pc.promo_code_id;
\! concurrency/wait_until.sh 7.5 B
INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct)
SELECT :bk2, promo_code_id, discount_pct FROM promo_code WHERE code = 'LASTRR';
\! concurrency/wait_until.sh 8.5 B
COMMIT;

\echo '=== Part 3: SERIALIZABLE -> one of the two transactions is aborted'
\! concurrency/wait_until.sh 11.5 B
BEGIN ISOLATION LEVEL SERIALIZABLE;
:uses_left 'LASTSER' GROUP BY pc.promo_code_id;
\! concurrency/wait_until.sh 12.5 B
INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct)
SELECT :bk3, promo_code_id, discount_pct FROM promo_code WHERE code = 'LASTSER';
\! concurrency/wait_until.sh 13.5 B
COMMIT;
\echo 'serialization failure: the application retries the whole transaction'
\! concurrency/wait_until.sh 14 B
BEGIN ISOLATION LEVEL SERIALIZABLE;
:uses_left 'LASTSER' GROUP BY pc.promo_code_id;
\echo 'retry: no use left, so B does not redeem the code'
ROLLBACK;

\echo '=== Part 4: the real schema, trigger 7 locks the promo code row'
\! concurrency/wait_until.sh 16.5 B
SET session_replication_role = origin;
BEGIN;
INSERT INTO promo_redemption (booking_id, promo_code_id)
SELECT :bk4, promo_code_id FROM promo_code WHERE code = 'LASTFIX';
\! concurrency/wait_until.sh 0 B
\echo 'B waited for A''s COMMIT (promo_code row locked by trigger 7), then counted 2 uses and was rejected'
ROLLBACK;
