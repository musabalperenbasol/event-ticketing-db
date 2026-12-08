-- 02_functions.sql
-- Functions: booking_total (seat_map and promo_uses_left follow later).

SET search_path = ticket;

-- ---------------------------------------------------------------------------
-- booking_total(booking_id)  (BR9)
--
--   subtotal  = sum of the line prices (copied at booking time, BR4)
--   discount  = subtotal * promo discount %          (0 without a promo code)
--   fee       = 10.00 TRY service fee per ticket (= per line)
--   total     = (subtotal - discount + fee) * 1.20   (20 % VAT)
--
-- Each step is rounded to kuruş (2 decimals). A booking without lines costs
-- 0.00. Trigger 3 stores the result in booking.total_amount; this function is
-- the single place where the formula is written down.
-- ---------------------------------------------------------------------------
CREATE FUNCTION booking_total(p_booking_id integer)
RETURNS numeric(12,2)
LANGUAGE sql
STABLE
AS $$
  WITH l AS (
    SELECT coalesce(sum(bl.unit_price), 0)::numeric(12,2) AS subtotal,
           count(*)                                       AS tickets
    FROM booking_line bl
    WHERE bl.booking_id = p_booking_id
  ),
  d AS (
    SELECT round(l.subtotal * coalesce(pr.discount_pct, 0) / 100, 2) AS discount
    FROM l
    LEFT JOIN promo_redemption pr ON pr.booking_id = p_booking_id
  )
  SELECT round((l.subtotal - d.discount + 10.00 * l.tickets) * 1.20, 2)::numeric(12,2)
  FROM l, d;
$$;

COMMENT ON FUNCTION booking_total(integer) IS
  'BR9: (sum of line prices - promo discount + 10.00 TRY per ticket) + 20 % VAT, in TRY.';
