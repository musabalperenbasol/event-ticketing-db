-- seat_history_break.sql
-- Makes exactly ONE seat history row inconsistent: the latest history row of
-- seat PAR A-1 in performance P-9001 now says SOLD, while its current status
-- (performance_seat) is still HELD. Seat A-1 of P-9002 (also HELD) and the
-- other seats are not touched. Triggers only guard INSERTs into the history, so this UPDATE
-- (as the table owner) goes through; in production UPDATE on the history is
-- revoked (05_security.sql).
--
-- Expected result of sql/08_checks.sql: only check 6
-- ("BR6 current seat status = latest history row") fails, with 1 bad row,
-- and the row it names is P-9001 PAR A-1 and nothing else.

SET search_path = ticket;

UPDATE seat_status_history h
SET new_status = 'SOLD'
FROM seat s, performance p
WHERE s.seat_id = h.seat_id AND s.row_label = 'A' AND s.seat_number = 1
  AND p.performance_id = h.performance_id AND p.performance_code = 'P-9001'
  AND h.new_status = 'HELD';
