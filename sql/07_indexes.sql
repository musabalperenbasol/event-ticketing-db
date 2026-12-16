-- 07_indexes.sql
-- Indexes, and the EXPLAIN (ANALYZE, BUFFERS) measurements that justify them.
--
-- The build runs this file without variables: it only creates the indexes
-- (the EXPLAIN parts are skipped). The measurements are meant for the
-- performance data:
--     ./build.sh
--     psql -d ticketing -f perf/generate_perf_data.sql
--     psql -d ticketing -v explain=1 -f sql/07_indexes.sql
-- With explain=1 every experiment drops its index, runs ANALYZE, shows the
-- plan BEFORE, creates the index, runs ANALYZE again and shows the plan
-- AFTER. Each query is run once before its EXPLAIN, so both plans read from
-- a warm cache (Buffers: shared hit) and the timings compare the plans, not
-- the disk. The output of such a run is docs/explain_output.txt; the reading
-- of the plans is in docs/REPORT.pdf (section "Indexes and EXPLAIN").
--
-- Indexes (kind -> experiment):
--   performance_event_id_ix     FK index used by joins        E1 (Query 7)
--   booking_sale_ix             partial + composite           E1 (Query 7)
--   history_performance_time_ix composite                     E2 (Query 19)
--   performance_seat_holder_ix  FK index used by joins        E3 (seats of a booking; trigger 2)
--   history_day_ix              expression                    E4 (seat changes of one day)
--   (history_performance_time_ix  NOT used for the whole season E5)
-- (organizer, staff and customer already have expression indexes on
-- lower(email) in 01_schema.sql: they enforce case-insensitive uniqueness.)

SET search_path = ticket;

\if :{?explain}
\else
\set explain 0
\endif

\if :explain
\echo 'ANALYZE runs before every measurement (planner statistics up to date).'
SELECT count(*) AS seat_status_history_rows FROM seat_status_history;
SELECT count(*) AS booking_rows FROM booking;
\endif

-- ===========================================================================
-- E1  Query 7: events with no ticket sold in the last 90 days of the data.
-- For each event a correlated subquery looks for its sales through
-- performance -> booking. Without indexes both lookups are sequential scans
-- of the whole tables, repeated for every event.
--
--   performance_event_id_ix  performance.event_id is the FK to event; the
--       join "performances of this event" (18 of 720 rows) becomes an index
--       lookup instead of a scan.
--   booking_sale_ix (performance_id, confirmed_at) WHERE status is a sale:
--       composite: performance_id first, because the join gives it by
--       equality; confirmed_at second, so max(confirmed_at) and the 90-day
--       range are read from the same index entries. All columns the query
--       needs are in the index, so it is read with an Index Only Scan.
--       partial: only CONFIRMED / CHECKED_IN bookings are sales; HELD,
--       EXPIRED and CANCELLED bookings (12 %) are never looked up here, so
--       they are left out and the index is smaller.
-- ===========================================================================
\if :explain
\echo
\echo '=== E1 Query 7 (FK index + partial composite index) =================='
DROP INDEX IF EXISTS performance_event_id_ix;
DROP INDEX IF EXISTS booking_sale_ix;
ANALYZE performance;
ANALYZE booking;
\set q7 'WITH data_end AS (SELECT max(confirmed_at) AS at FROM booking) SELECT e.event_code, e.title, e.kind, (SELECT max(b.confirmed_at) FROM booking b JOIN performance p ON p.performance_id = b.performance_id WHERE p.event_id = e.event_id AND b.status IN (''CONFIRMED'', ''CHECKED_IN'')) AS last_sale FROM event e, data_end d WHERE NOT EXISTS (SELECT 1 FROM booking b JOIN performance p ON p.performance_id = b.performance_id WHERE p.event_id = e.event_id AND b.status IN (''CONFIRMED'', ''CHECKED_IN'') AND b.confirmed_at > d.at - interval ''90 days'' AND b.confirmed_at <= d.at) ORDER BY last_sale NULLS FIRST, e.event_code'
\o /dev/null
:q7;
\o
\echo '--- E1 BEFORE (no index)'
EXPLAIN (ANALYZE, BUFFERS) :q7;
\endif

CREATE INDEX performance_event_id_ix ON performance (event_id);

\if :explain
ANALYZE performance;
\echo '--- E1 AFTER step 1: performance_event_id_ix'
EXPLAIN (ANALYZE, BUFFERS) :q7;
\endif

CREATE INDEX booking_sale_ix ON booking (performance_id, confirmed_at)
  WHERE status IN ('CONFIRMED', 'CHECKED_IN');

\if :explain
ANALYZE booking;
\echo '--- E1 AFTER step 2: + booking_sale_ix'
EXPLAIN (ANALYZE, BUFFERS) :q7;
\endif

-- ===========================================================================
-- E2  Query 19: the seat status history of one performance in time order,
-- with a running count of available seats (window function).
--
--   history_performance_time_ix (performance_id, changed_at, history_id):
--       performance_id first: the query asks for ONE performance (equality);
--       then changed_at, history_id: the ORDER BY of the query and of its
--       window. The full scan of the table disappears: the index jumps to
--       the ~150 rows of the performance. For so few rows the planner takes
--       a Bitmap scan and sorts them itself (cheap); with the time columns
--       in the index the same index also answers "changes of a performance
--       between two times" and can return rows already sorted (Index Scan)
--       when that is cheaper. The reverse order (changed_at first) could not
--       jump to one performance.
-- ===========================================================================
\if :explain
\echo
\echo '=== E2 Query 19 (composite index) ===================================='
DROP INDEX IF EXISTS history_performance_time_ix;
ANALYZE seat_status_history;
\set q19 'SELECT h.changed_at, h.history_id, s.section_id, s.row_label || s.seat_number AS seat, h.old_status, h.new_status, b.booking_code, h.reason, sum(CASE WHEN h.new_status = ''AVAILABLE'' THEN 1 ELSE 0 END - CASE WHEN h.old_status = ''AVAILABLE'' THEN 1 ELSE 0 END) OVER (ORDER BY h.changed_at, h.history_id) AS available_after FROM seat_status_history h JOIN performance p ON p.performance_id = h.performance_id JOIN seat s ON s.seat_id = h.seat_id LEFT JOIN booking b ON b.booking_id = h.booking_id WHERE p.performance_code = ''P-0006'' ORDER BY h.changed_at, h.history_id'
\o /dev/null
:q19;
\o
\echo '--- E2 BEFORE (no index)'
EXPLAIN (ANALYZE, BUFFERS) :q19;
\endif

CREATE INDEX history_performance_time_ix ON seat_status_history (performance_id, changed_at, history_id);

\if :explain
ANALYZE seat_status_history;
\echo '--- E2 AFTER: history_performance_time_ix'
EXPLAIN (ANALYZE, BUFFERS) :q19;
\endif

-- ===========================================================================
-- E3  The seats held or sold for one booking (join booking ->
-- performance_seat on the FK held_by_booking_id). Trigger 2 runs this lookup
-- for every booking that expires or is cancelled, and move_booking for every
-- move; the customer service screen "show the seats of booking B-..." too.
--
--   performance_seat_holder_ix (held_by_booking_id): the FK column of the
--       join. Without it every lookup scans all current seat statuses
--       (one row per seat and performance). Generating the performance data
--       showed the cost: expiring 4,000 bookings took 31 s without it.
-- ===========================================================================
\if :explain
\echo
\echo '=== E3 seats of one booking (FK index used by a join) ================'
DROP INDEX IF EXISTS performance_seat_holder_ix;
ANALYZE performance_seat;
\set q_holder 'SELECT b.booking_code, p.performance_code, seat_label(ps.seat_id) AS seat, ps.status, ps.status_since FROM booking b JOIN performance_seat ps ON ps.held_by_booking_id = b.booking_id JOIN performance p ON p.performance_id = ps.performance_id WHERE b.booking_code = ''B-215000'' ORDER BY ps.seat_id'
\o /dev/null
:q_holder;
\o
\echo '--- E3 BEFORE (no index)'
EXPLAIN (ANALYZE, BUFFERS) :q_holder;
\endif

CREATE INDEX performance_seat_holder_ix ON performance_seat (held_by_booking_id);

\if :explain
ANALYZE performance_seat;
\echo '--- E3 AFTER: performance_seat_holder_ix'
EXPLAIN (ANALYZE, BUFFERS) :q_holder;
\endif

-- ===========================================================================
-- E4  Expression index: all seat status changes of one calendar day in
-- Turkey (the daily activity report of the box office). The day of a
-- timestamptz depends on the time zone, so the query (and the index) use
-- the expression (changed_at AT TIME ZONE 'Europe/Istanbul')::date, which is
-- IMMUTABLE (fixed zone). A plain index on changed_at would also work with
-- a range [day, day + 1), but the report filters by the expression, and
-- PostgreSQL uses an expression index only for the very same expression.
-- ===========================================================================
\if :explain
\echo
\echo '=== E4 seat changes of one day (expression index) ===================='
DROP INDEX IF EXISTS history_day_ix;
ANALYZE seat_status_history;
\set q_day 'SELECT h.new_status, count(*) AS changes, count(DISTINCT h.performance_id) AS performances FROM seat_status_history h WHERE (h.changed_at AT TIME ZONE ''Europe/Istanbul'')::date = DATE ''2025-06-14'' GROUP BY h.new_status ORDER BY h.new_status'
\o /dev/null
:q_day;
\o
\echo '--- E4 BEFORE (no index)'
EXPLAIN (ANALYZE, BUFFERS) :q_day;
\endif

CREATE INDEX history_day_ix ON seat_status_history (((changed_at AT TIME ZONE 'Europe/Istanbul')::date));

\if :explain
ANALYZE seat_status_history;
\echo '--- E4 AFTER: history_day_ix'
EXPLAIN (ANALYZE, BUFFERS) :q_day;

-- ===========================================================================
-- E5  An available index that is NOT used: the seat changes of the whole
-- archived 2025 season, i.e. of every performance from the first 2025
-- performance on. history_performance_time_ix starts with performance_id,
-- so it could answer "performance_id >= x", but the condition matches about
-- 90 % of all history rows. An index would then read nearly every table
-- page anyway (in index order) plus the index itself; one sequential pass
-- over the table is cheaper. The planner knows the share from the
-- statistics of ANALYZE (histogram of performance_id) and keeps the
-- sequential scan. Forcing the index (enable_seqscan = off, then also
-- enable_bitmapscan = off) shows that the planner was right: both are slower.
-- A second reason an index is not used: a different expression. The cast
-- changed_at::date depends on the session's TimeZone (it is only STABLE), so
-- it is not the expression of history_day_ix and that index is not used.
-- ===========================================================================
\echo
\echo '=== E5 index available but not used ================================='
SELECT min(performance_id) AS first_2025 FROM performance WHERE performance_code LIKE 'P-25%' \gset
\set q_season 'SELECT h.new_status, count(*) AS changes FROM seat_status_history h WHERE h.performance_id >= ' :first_2025 ' GROUP BY h.new_status ORDER BY h.new_status'
SELECT count(*) FILTER (WHERE performance_id >= :first_2025) AS rows_2025_season, count(*) AS all_rows,
       round(100.0 * count(*) FILTER (WHERE performance_id >= :first_2025) / count(*), 1) AS percent
FROM seat_status_history;
\o /dev/null
:q_season;
:q_season;
\o
\echo '--- E5 whole 2025 season: index NOT used (Seq Scan)'
EXPLAIN (ANALYZE, BUFFERS) :q_season;
\echo '--- E5 the same with enable_seqscan = off: Bitmap scan of the index, slower'
SET enable_seqscan = off;
\o /dev/null
:q_season;
\o
EXPLAIN (ANALYZE, BUFFERS) :q_season;
\echo '--- E5 the same with enable_seqscan = off and enable_bitmapscan = off: Index Scan, slower'
SET enable_bitmapscan = off;
EXPLAIN (ANALYZE, BUFFERS) :q_season;
RESET enable_seqscan;
RESET enable_bitmapscan;
\echo '--- E5 one day, but written as changed_at::date: other expression, history_day_ix NOT used'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM seat_status_history h WHERE h.changed_at::date = DATE '2025-06-14';
\endif

ANALYZE;
