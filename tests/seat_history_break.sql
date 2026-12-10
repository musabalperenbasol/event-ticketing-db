-- seat_history_break.sql
-- Makes exactly ONE seat history row inconsistent: the latest history row of
-- seat A-1 now says SOLD, while its current status (performance_seat) is
-- still HELD. Triggers only guard INSERTs into the history, so this UPDATE
-- (as the table owner) goes through; in production UPDATE on the history is
-- revoked (05_security.sql).
--
-- Expected result of sql/08_checks.sql: only check 6
-- ("BR6 current seat status = latest history row") fails, with 1 bad row.

SET search_path = ticket;

UPDATE seat_status_history h
SET new_status = 'SOLD'
FROM seat s
WHERE s.seat_id = h.seat_id AND s.row_label = 'A' AND s.seat_number = 1
  AND h.new_status = 'HELD';
