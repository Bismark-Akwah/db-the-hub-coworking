-- =============================================================================
-- The Hub Coworking: business queries (BUSINESS_QUESTIONS.md)
-- File: sql/05_business_queries.sql   (run after 04_import_legacy_data.sql)
--
-- Each business question is answered by one parameterised SQL function whose
-- body is the query itself. The answers to the questions as asked are produced
-- by sql/06_answer_business_questions.sql, which calls these functions; the
-- tests call the very same functions, so what is tested is what answers.
--
-- BEGIN ATOMIC (SQL-standard function body): PostgreSQL parses and checks the
-- query when the function is created, and records which tables and columns it
-- uses. A typo fails at build time, and a column the report depends on cannot
-- be dropped by accident.
--
-- Shared conventions
--   * A month is [first day, first day of next month): starts_at >= start AND starts_at < end.
--   * Hours booked = ends_at - starts_at, CONFIRMED bookings only (AMB-20).
--   * "The plan for a month" = the plan in force on the month's last day,
--     the same rule used for invoicing (AMB-13, AMB-22).
--   * Revenue = invoices that are ISSUED or PAID (AMB-15).
-- =============================================================================

BEGIN;
SET LOCAL search_path = hub, public;

-- -----------------------------------------------------------------------------
-- Q1. How well is each room used?
-- One-line note: for EVERY room, confirmed hours booked in the month divided by
-- its weekday 09:00-17:00 hours, with rooms nobody booked shown as 0%.
-- -----------------------------------------------------------------------------
CREATE FUNCTION room_utilisation(p_month date)
RETURNS TABLE (room text, booked_hours integer, available_hours integer, utilisation_pct numeric)
LANGUAGE sql STABLE
BEGIN ATOMIC
    WITH period AS (
        SELECT date_trunc('month', p_month::timestamp)                       AS month_start,
               date_trunc('month', p_month::timestamp) + interval '1 month'  AS month_end
    ),
    capacity AS (
        -- 8 bookable hours (09:00 to 17:00) on each Monday to Friday of the month (AMB-25)
        SELECT (8 * count(*))::integer AS hours
        FROM period p
        CROSS JOIN generate_series(p.month_start, p.month_end - interval '1 day', interval '1 day') AS d(day)
        WHERE extract(isodow FROM d.day) BETWEEN 1 AND 5
    )
    SELECT r.name,
           coalesce(sum(extract(epoch FROM b.ends_at - b.starts_at) / 3600), 0)::integer,
           c.hours,
           round(100 * coalesce(sum(extract(epoch FROM b.ends_at - b.starts_at) / 3600), 0) / c.hours, 2)
    FROM resource r
    CROSS JOIN period p
    CROSS JOIN capacity c
    -- LEFT JOIN keeps rooms with no matching bookings. The booking filters sit in
    -- the ON clause: in WHERE they would remove those rooms again.
    LEFT JOIN booking b
           ON b.resource_id = r.resource_id
          AND b.status      = 'CONFIRMED'
          AND b.starts_at  >= p.month_start
          AND b.starts_at  <  p.month_end
    WHERE r.resource_type = 'ROOM'
    GROUP BY r.resource_id, r.name, c.hours
    ORDER BY r.name;
END;

-- -----------------------------------------------------------------------------
-- Q2. How much revenue does each member bring?
-- One-line note: for EVERY member and every month in the range, the amount
-- invoiced (issued or paid; drafts and void invoices excluded), 0 if none.
-- -----------------------------------------------------------------------------
CREATE FUNCTION member_revenue(p_from_month date, p_to_month date)
RETURNS TABLE (member_id integer, member_name text, email text, billing_month date, invoiced_amount numeric)
LANGUAGE sql STABLE
BEGIN ATOMIC
    SELECT m.member_id,
           m.full_name,
           m.email,
           mo.month_start::date,
           coalesce(sum(v.total_amount), 0)
    FROM member m
    -- every member x every month, so a month without an invoice still appears as 0
    CROSS JOIN generate_series(date_trunc('month', p_from_month::timestamp),
                               date_trunc('month', p_to_month::timestamp),
                               interval '1 month') AS mo(month_start)
    LEFT JOIN invoice_summary v
           ON v.member_id     = m.member_id
          AND v.billing_month = mo.month_start::date
          AND v.status IN ('ISSUED', 'PAID')
    GROUP BY m.member_id, m.full_name, m.email, mo.month_start
    ORDER BY m.full_name, mo.month_start;
END;

-- -----------------------------------------------------------------------------
-- Q3. Which members are barely using what they pay for?
-- One-line note: members whose confirmed ROOM hours in the month are fewer than
-- the room hours included in the plan they hold on the month's last day, with
-- members who booked nothing counted as 0 hours.
-- -----------------------------------------------------------------------------
CREATE FUNCTION underused_members(p_month date)
RETURNS TABLE (member_name text, email text, plan_code text, included_room_hours integer,
               room_hours_used integer, unused_room_hours integer, allowance_used_pct numeric)
LANGUAGE sql STABLE
BEGIN ATOMIC
    WITH period AS (
        SELECT date_trunc('month', p_month::timestamp)                                          AS month_start,
               date_trunc('month', p_month::timestamp) + interval '1 month'                     AS month_end,
               (date_trunc('month', p_month::timestamp) + interval '1 month - 1 day')::date     AS last_day
    ),
    room_use AS (
        -- room hours per member, aggregated BEFORE joining, so joining plan data cannot multiply rows
        SELECT b.member_id,
               sum(extract(epoch FROM b.ends_at - b.starts_at) / 3600)::integer AS hours
        FROM booking b
        JOIN resource r ON r.resource_id = b.resource_id
        CROSS JOIN period p
        WHERE r.resource_type = 'ROOM'                 -- only room hours count (AMB-21)
          AND b.status        = 'CONFIRMED'
          AND b.starts_at    >= p.month_start
          AND b.starts_at    <  p.month_end
        GROUP BY b.member_id
    )
    SELECT m.full_name,
           m.email,
           pl.code,
           pv.included_room_hours,
           coalesce(u.hours, 0),
           pv.included_room_hours - coalesce(u.hours, 0),
           round(100.0 * coalesce(u.hours, 0) / nullif(pv.included_room_hours, 0), 1)
    FROM period p
    -- the membership in force on the last day: members with no plan have no allowance to under-use
    JOIN membership ms
      ON daterange(ms.valid_from, ms.valid_to, '[)') @> p.last_day
    JOIN member m  ON m.member_id = ms.member_id
    JOIN plan pl   ON pl.plan_id  = ms.plan_id
    -- the plan's terms (allowance) in force on that same day
    JOIN plan_version_period pv
      ON pv.plan_id = ms.plan_id
     AND p.last_day >= pv.effective_from
     AND (pv.effective_to IS NULL OR p.last_day < pv.effective_to)
    -- LEFT JOIN: a member with no room bookings still appears, with 0 hours used
    LEFT JOIN room_use u ON u.member_id = m.member_id
    WHERE coalesce(u.hours, 0) < pv.included_room_hours   -- strictly fewer (AMB-21)
    ORDER BY pv.included_room_hours - coalesce(u.hours, 0) DESC, m.full_name;
END;

-- -----------------------------------------------------------------------------
-- Q4a. Reconstruct an invoice, for a dispute.
-- One-line note: an invoice's header and every line with the plan version and
-- unit price it charged, plus the plan the member held on the issue date as an
-- independent cross-check from the membership history.
-- -----------------------------------------------------------------------------
CREATE FUNCTION invoice_reconstruction(p_invoice_no text)
RETURNS TABLE (invoice_no text, member_name text, billed_to text, billing_month date, issued_on date,
               status text, line_no integer, line_type text, description text, plan_charged text,
               plan_version_from date, quantity integer, unit_price numeric, line_amount numeric,
               invoice_total numeric, plan_held_on_issue_date text)
LANGUAGE sql STABLE
BEGIN ATOMIC
    SELECT i.invoice_no,
           m.full_name,
           coalesce(c.name, m.full_name),              -- company if the invoice was addressed to it
           i.billing_month,
           i.issued_on,
           i.status,
           l.line_no,
           l.line_type,
           l.description,
           p.code,
           pv.effective_from,
           l.quantity,
           l.unit_price,
           l.line_amount,
           sum(l.line_amount) OVER (),                 -- total of all lines of this invoice
           held.code
    FROM invoice i
    JOIN member m          ON m.member_id = i.member_id
    LEFT JOIN company c    ON c.company_id = i.billed_to_company_id
    JOIN invoice_line l    ON l.invoice_id = i.invoice_id
    LEFT JOIN plan_version pv ON pv.plan_version_id = l.plan_version_id
    LEFT JOIN plan p       ON p.plan_id = pv.plan_id
    LEFT JOIN LATERAL (
        SELECT p2.code
        FROM membership ms
        JOIN plan p2 ON p2.plan_id = ms.plan_id
        WHERE ms.member_id = i.member_id
          AND daterange(ms.valid_from, ms.valid_to, '[)') @> i.issued_on
    ) held ON true
    WHERE i.invoice_no = p_invoice_no
    ORDER BY l.line_no;
END;

-- -----------------------------------------------------------------------------
-- Q4b. Why does one invoice differ from another?
-- One-line note: two invoices of the same member side by side (total, plan and
-- fee charged), the difference, and the recorded plan change between their
-- issue dates, with who recorded it, that explains the difference.
-- -----------------------------------------------------------------------------
CREATE FUNCTION invoice_comparison(p_invoice_a text, p_invoice_b text)
RETURNS TABLE (invoice_a text, total_a numeric, plan_a text, fee_a numeric,
               invoice_b text, total_b numeric, plan_b text, fee_b numeric,
               difference numeric, plan_changed_on date, change_recorded_by text, explanation text)
LANGUAGE sql STABLE
BEGIN ATOMIC
    WITH inv AS (
        SELECT i.invoice_no, i.member_id, i.issued_on, s.total_amount,
               p.code AS plan_code, pv.plan_version_id, pv.monthly_fee
        FROM invoice i
        JOIN invoice_summary s         ON s.invoice_id = i.invoice_id
        LEFT JOIN invoice_line l       ON l.invoice_id = i.invoice_id AND l.line_type = 'PLAN_FEE'
        LEFT JOIN plan_version pv      ON pv.plan_version_id = l.plan_version_id
        LEFT JOIN plan p               ON p.plan_id = pv.plan_id
        WHERE i.invoice_no IN (p_invoice_a, p_invoice_b)
    )
    SELECT a.invoice_no, a.total_amount, a.plan_code, a.monthly_fee,
           b.invoice_no, b.total_amount, b.plan_code, b.monthly_fee,
           b.total_amount - a.total_amount,
           chg.valid_from,
           chg.recorded_by,
           CASE
               WHEN a.plan_code <> b.plan_code THEN
                   format('Plan changed from %s (%s GHS a month) to %s (%s GHS a month) on %s, recorded by %s.',
                          a.plan_code, a.monthly_fee, b.plan_code, b.monthly_fee,
                          chg.valid_from, coalesce(chg.recorded_by, 'an unknown person'))
               WHEN a.plan_version_id <> b.plan_version_id THEN
                   format('Same plan %s, but its monthly fee changed from %s to %s GHS.',
                          a.plan_code, a.monthly_fee, b.monthly_fee)
               WHEN a.total_amount <> b.total_amount THEN
                   'Same plan and fee: the difference comes from extra room hours.'
               ELSE 'The invoices are for the same amount.'
           END
    FROM inv a
    JOIN inv b ON a.invoice_no = p_invoice_a
              AND b.invoice_no = p_invoice_b
              AND b.member_id  = a.member_id           -- only compare a member with themselves
    -- the latest membership that started between the two issue dates
    LEFT JOIN LATERAL (
        SELECT ms.valid_from, s.full_name AS recorded_by
        FROM membership ms
        LEFT JOIN audit_event ae
               ON ae.table_name = 'membership' AND ae.action = 'INSERT'
              AND ae.record_key = ms.membership_id::text
        LEFT JOIN staff s ON s.staff_id = ae.staff_id
        WHERE ms.member_id  = a.member_id
          AND ms.valid_from >  least(a.issued_on, b.issued_on)
          AND ms.valid_from <= greatest(a.issued_on, b.issued_on)
        ORDER BY ms.valid_from DESC
        LIMIT 1
    ) chg ON true;
END;

-- -----------------------------------------------------------------------------
-- Q5. Which plan was a member on, on a given date?
-- One-line note: for EVERY member, the plan whose membership period contains
-- the date and that plan's terms on that date; no plan shown if none recorded.
-- -----------------------------------------------------------------------------
CREATE FUNCTION plan_on_date(p_on date)
RETURNS TABLE (member_name text, email text, plan_code text, plan_name text,
               held_from date, held_until_excl date, monthly_fee numeric, included_room_hours integer)
LANGUAGE sql STABLE
BEGIN ATOMIC
    SELECT m.full_name,
           m.email,
           p.code,
           p.name,
           ms.valid_from,
           ms.valid_to,
           pv.monthly_fee,
           pv.included_room_hours
    FROM member m
    -- half-open range: on the day of a change the NEW plan applies (AMB-09)
    LEFT JOIN membership ms
           ON ms.member_id = m.member_id
          AND daterange(ms.valid_from, ms.valid_to, '[)') @> p_on
    LEFT JOIN plan p ON p.plan_id = ms.plan_id
    LEFT JOIN plan_version_period pv
           ON pv.plan_id = ms.plan_id
          AND p_on >= pv.effective_from
          AND (pv.effective_to IS NULL OR p_on < pv.effective_to)
    ORDER BY m.full_name;
END;

COMMENT ON FUNCTION room_utilisation(date)          IS 'Q1: every room''s confirmed booked hours as a share of weekday 09:00-17:00 hours in the month, unbooked rooms at 0%.';
COMMENT ON FUNCTION member_revenue(date, date)       IS 'Q2: issued or paid invoice amounts per member per month, 0 where none.';
COMMENT ON FUNCTION underused_members(date)          IS 'Q3: members with fewer confirmed room hours in the month than their plan includes, non-bookers counted as 0.';
COMMENT ON FUNCTION invoice_reconstruction(text)     IS 'Q4a: an invoice with each line''s plan version and price, cross-checked against membership history.';
COMMENT ON FUNCTION invoice_comparison(text, text)   IS 'Q4b: two invoices side by side with the recorded plan or price change that explains the difference.';
COMMENT ON FUNCTION plan_on_date(date)               IS 'Q5: every member''s plan and its terms on a given date, empty where no plan is recorded.';

COMMIT;
