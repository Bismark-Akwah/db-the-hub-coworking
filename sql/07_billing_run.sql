-- =============================================================================
-- The Hub Coworking: improvement - automated monthly billing run
-- File: sql/07_billing_run.sql   (run after 05_business_queries.sql)
--
-- The problem it solves
--   Invoices were typed by hand. Nothing tied an invoice to the plan the member
--   actually held, which is how Zainab's January/February dispute arose, and the
--   plans' extra-room-hour fees (40 to 60 GHS an hour) were never charged at all.
--
-- What it adds
--   billing_preview(month)           read-only: what each member WOULD be billed,
--                                    line by line, and why
--   generate_monthly_invoices(month) creates DRAFT invoices from that preview for
--                                    every member not yet invoiced for the month
--
-- The rules are the ones already agreed in MODEL.md, nothing new:
--   * the plan billed is the plan held on the month's LAST day, at the price in
--     force that day, with no proration (AMB-13)
--   * included room hours are compared with CONFIRMED ROOM bookings in the month
--     (AMB-21); every hour beyond the allowance is charged at the plan version's
--     extra_room_hour_fee
--   * invoices go to the company when the member has invoice_to_company (BR08)
--
-- Invoices are created as DRAFT on purpose: staff review them, then issue them
-- (status ISSUED + issued_on), which locks them (Stage 4 rules). The run never
-- issues anything by itself.
-- =============================================================================

BEGIN;
SET LOCAL search_path = hub, public;

-- -----------------------------------------------------------------------------
-- billing_preview: every invoice line the month would produce.
-- One-line note: for every member holding a plan on the month's last day, a
-- PLAN_FEE line at that day's price, plus an EXTRA_ROOM_HOURS line when confirmed
-- room hours in the month exceed the plan's included hours.
-- -----------------------------------------------------------------------------
CREATE FUNCTION billing_preview(p_month date)
RETURNS TABLE (member_id integer, member_name text, billed_to_company_id integer,
               plan_code text, room_hours_used integer, included_room_hours integer,
               line_no integer, line_type text, plan_version_id integer,
               description text, quantity integer, unit_price numeric, line_amount numeric)
LANGUAGE sql STABLE
BEGIN ATOMIC
    WITH period AS (
        SELECT date_trunc('month', p_month::timestamp)                                      AS month_start,
               date_trunc('month', p_month::timestamp) + interval '1 month'                 AS month_end,
               (date_trunc('month', p_month::timestamp) + interval '1 month - 1 day')::date AS last_day
    ),
    room_use AS (
        -- the same usage rule as Q3: confirmed ROOM hours, aggregated before joining
        SELECT b.member_id,
               sum(extract(epoch FROM b.ends_at - b.starts_at) / 3600)::integer AS hours
        FROM booking b
        JOIN resource r ON r.resource_id = b.resource_id
        CROSS JOIN period p
        WHERE r.resource_type = 'ROOM'
          AND b.status        = 'CONFIRMED'
          AND b.starts_at    >= p.month_start
          AND b.starts_at    <  p.month_end
        GROUP BY b.member_id
    ),
    billable AS (
        SELECT m.member_id,
               m.full_name,
               CASE WHEN m.invoice_to_company THEN m.company_id END AS billed_to_company_id,
               pl.code                                              AS plan_code,
               pl.name                                              AS plan_name,
               pv.plan_version_id,
               pv.monthly_fee,
               pv.included_room_hours,
               pv.extra_room_hour_fee,
               coalesce(u.hours, 0)                                 AS hours_used,
               to_char(p.month_start, 'FMMonth YYYY')               AS month_label
        FROM period p
        -- the membership held on the last day (AMB-13): no plan that day, nothing to bill
        JOIN membership ms ON daterange(ms.valid_from, ms.valid_to, '[)') @> p.last_day
        JOIN member m      ON m.member_id = ms.member_id
        JOIN plan pl       ON pl.plan_id  = ms.plan_id
        -- the plan's price and allowance in force on that same day
        JOIN plan_version_period pv
          ON pv.plan_id = ms.plan_id
         AND p.last_day >= pv.effective_from
         AND (pv.effective_to IS NULL OR p.last_day < pv.effective_to)
        -- LEFT JOIN: members who booked nothing are still billed their plan fee
        LEFT JOIN room_use u ON u.member_id = m.member_id
    )
    SELECT member_id, full_name, billed_to_company_id, plan_code, hours_used, included_room_hours,
           1, 'PLAN_FEE', plan_version_id,
           format('%s plan monthly fee, %s', plan_name, month_label),
           1, monthly_fee, monthly_fee
    FROM billable
    UNION ALL
    SELECT member_id, full_name, billed_to_company_id, plan_code, hours_used, included_room_hours,
           2, 'EXTRA_ROOM_HOURS', plan_version_id,
           format('Meeting room hours beyond the %s included (%s used), %s',
                  included_room_hours, hours_used, month_label),
           hours_used - included_room_hours, extra_room_hour_fee,
           (hours_used - included_room_hours) * extra_room_hour_fee
    FROM billable
    WHERE hours_used > included_room_hours
    ORDER BY 2, 7;
END;

-- -----------------------------------------------------------------------------
-- generate_monthly_invoices: turn the preview into DRAFT invoices.
--
-- * Safe to run again: members who already have a non-void invoice for the month
--   are skipped, so a second run only fills gaps (and the partial unique index
--   invoice_one_per_member_month would refuse a duplicate anyway).
-- * Needs an acting staff member: invoices are audited (HB001 otherwise).
-- * Invoice numbers continue the INV-nnn series. A database sequence would
--   burn numbers on every failed or rolled-back run, leaving gaps that
--   accountants (and tax auditors) ask about. Instead the next number is
--   max + 1, and the run locks the invoice table against other writers so two
--   runs cannot take the same number. The only gap possible is a DRAFT deleted
--   by staff, and the audit trail records that DELETE: who, when, which number.
-- -----------------------------------------------------------------------------
CREATE FUNCTION generate_monthly_invoices(p_month date)
RETURNS TABLE (invoice_no text, member_name text, billed_to text, line_count integer, total_amount numeric)
LANGUAGE plpgsql AS $$
#variable_conflict use_column
DECLARE
    v_month   date := date_trunc('month', p_month)::date;
    v_last_no integer;
    v_ids     integer[];
BEGIN
    PERFORM hub.current_staff_id();      -- refuse (HB001) before doing any work

    -- SHARE ROW EXCLUSIVE conflicts with itself and with every insert, update and
    -- delete on invoice: one billing run at a time; readers are not blocked.
    LOCK TABLE hub.invoice IN SHARE ROW EXCLUSIVE MODE;

    SELECT coalesce(max(substring(i.invoice_no FROM '^INV-(\d+)$')::integer), 0)
      INTO v_last_no
      FROM hub.invoice i;

    -- 1. one DRAFT invoice per member to bill, numbered in member-name order
    WITH to_bill AS (
        SELECT DISTINCT bp.member_id, bp.member_name, bp.billed_to_company_id
        FROM hub.billing_preview(v_month) bp
        WHERE NOT EXISTS (SELECT 1 FROM hub.invoice i
                          WHERE i.member_id = bp.member_id
                            AND i.billing_month = v_month
                            AND i.status <> 'VOID')
    ),
    numbered AS (
        SELECT t.*, v_last_no + row_number() OVER (ORDER BY t.member_name, t.member_id) AS n
        FROM to_bill t
    ),
    inserted AS (
        INSERT INTO hub.invoice (invoice_no, member_id, billed_to_company_id, billing_month)
        SELECT 'INV-' || lpad(n::text, greatest(3, length(n::text)), '0'),   -- INV-017 ... INV-1000
               member_id, billed_to_company_id, v_month
        FROM numbered
        RETURNING invoice_id
    )
    SELECT array_agg(invoice_id) INTO v_ids FROM inserted;

    IF v_ids IS NULL THEN
        RETURN;                          -- everyone is already invoiced for this month
    END IF;

    -- 2. their lines, exactly as previewed (a separate statement, so the line
    --    guard trigger sees the new DRAFT invoices)
    INSERT INTO hub.invoice_line (invoice_id, line_no, line_type, plan_version_id, description, quantity, unit_price)
    SELECT i.invoice_id, bp.line_no, bp.line_type, bp.plan_version_id, bp.description, bp.quantity, bp.unit_price
    FROM hub.invoice i
    JOIN hub.billing_preview(v_month) bp ON bp.member_id = i.member_id
    WHERE i.invoice_id = ANY (v_ids);

    RETURN QUERY
    SELECT s.invoice_no, m.full_name, coalesce(c.name, m.full_name), s.line_count::integer, s.total_amount
    FROM hub.invoice_summary s
    JOIN hub.member m       ON m.member_id = s.member_id
    LEFT JOIN hub.company c ON c.company_id = s.billed_to_company_id
    WHERE s.invoice_id = ANY (v_ids)
    ORDER BY s.invoice_no;
END;
$$;

COMMENT ON FUNCTION billing_preview(date) IS
    'Improvement: the invoice lines a month would produce (plan fee on the last day, plus room hours beyond the allowance), without writing anything.';
COMMENT ON FUNCTION generate_monthly_invoices(date) IS
    'Improvement: creates DRAFT invoices from billing_preview for members not yet invoiced that month; gapless INV numbers; needs hub.set_actor.';

COMMIT;
