-- =============================================================================
-- The Hub Coworking: import of the legacy CSV exports
-- File: sql/04_import_legacy_data.sql   (run after 03_reference_data.sql)
--
-- Prerequisite: the CSV files are inside the container at /tmp/data
--   docker cp data labdb:/tmp/
--
-- How it works
--   1. Each CSV is loaded unchanged into schema "staging" (all columns text).
--      The raw rows are kept afterwards, so every loaded value can be traced.
--   2. The rows are transformed into schema "hub" in ONE transaction. If any
--      step fails, nothing is loaded.
--   3. Nothing is silently dropped or changed. Every row that is rejected,
--      corrected or completed by inference is written to hub.import_issue
--      with the reason and the original row.
--
-- Ambiguity decisions (AMB-xx) are documented in MODEL.md section 3.
-- =============================================================================

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = hub, public;

-- =============================================================================
-- 1. Staging: the CSV files exactly as received
-- =============================================================================
DROP SCHEMA IF EXISTS staging CASCADE;
CREATE SCHEMA staging;
COMMENT ON SCHEMA staging IS 'Raw legacy CSV rows exactly as received. Read-only reference for the import.';

-- row_no numbers the data rows in file order (row 1 = first line after the header).
CREATE TABLE staging.bookings (
    row_no integer GENERATED ALWAYS AS IDENTITY,
    booking_id text, member_name text, company text, member_email text, current_plan text,
    resource text, resource_type text, hour_starting text, member_notes text
);
CREATE TABLE staging.invoices (
    row_no integer GENERATED ALWAYS AS IDENTITY,
    invoice_no text, member_email text, month text, amount_ghs text, status text
);
CREATE TABLE staging.plans (
    row_no integer GENERATED ALWAYS AS IDENTITY,
    plan text, monthly_fee_ghs text, included_room_hours text, extra_room_hour_ghs text
);
CREATE TABLE staging.plan_changes (
    row_no integer GENERATED ALWAYS AS IDENTITY,
    member_email text, old_plan text, new_plan text, changed_on text, changed_by text
);

-- \copy is run by psql (the client), so the files are read from the machine
-- psql runs on: here, inside the container. Empty CSV fields arrive as NULL.
\copy staging.bookings (booking_id, member_name, company, member_email, current_plan, resource, resource_type, hour_starting, member_notes) FROM '/tmp/data/bookings.csv' WITH (FORMAT csv, HEADER true)
\copy staging.invoices (invoice_no, member_email, month, amount_ghs, status) FROM '/tmp/data/invoices.csv' WITH (FORMAT csv, HEADER true)
\copy staging.plans (plan, monthly_fee_ghs, included_room_hours, extra_room_hour_ghs) FROM '/tmp/data/plans.csv' WITH (FORMAT csv, HEADER true)
\copy staging.plan_changes (member_email, old_plan, new_plan, changed_on, changed_by) FROM '/tmp/data/plan_changes.csv' WITH (FORMAT csv, HEADER true)

-- Every audited row created below is attributed to the migration account.
DO $$ BEGIN
    PERFORM hub.set_actor((SELECT staff_id FROM hub.staff WHERE full_name = 'Data Migration (system)'));
END $$;

-- =============================================================================
-- 2. Plans and their first price version
-- =============================================================================
INSERT INTO plan (code, name)
SELECT upper(btrim(s.plan)), initcap(lower(btrim(s.plan)))
FROM staging.plans s
ORDER BY s.row_no;

-- AMB-11: the source has no effective dates. 2025-01-01 is the earliest date
-- the data supports (every January invoice matches these prices).
INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
SELECT p.plan_id, DATE '2025-01-01',
       s.monthly_fee_ghs::numeric, s.included_room_hours::integer, s.extra_room_hour_ghs::numeric
FROM staging.plans s
JOIN plan p ON p.code = upper(btrim(s.plan));

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'plans.csv', 'all rows', 'INFERRED',
       'No effective date in the source. Each price was recorded as a plan version effective from 2025-01-01, the earliest date the data supports (AMB-11).',
       jsonb_agg(to_jsonb(s) - 'row_no' ORDER BY s.row_no)
FROM staging.plans s;

-- All three physical plans include desks and meeting rooms: members on each
-- plan booked both kinds of resource in February.
INSERT INTO plan_entitlement (plan_version_id, service_code)
SELECT pv.plan_version_id, v.service_code
FROM plan_version pv
CROSS JOIN (VALUES ('DESK_ACCESS'), ('MEETING_ROOM_ACCESS')) AS v(service_code);

-- =============================================================================
-- 3. Companies and members
--
-- The bookings export repeats member details on every row. A member is
-- identified by email, compared case-insensitively (AMB-02). Their details
-- are the most common value across their rows; rows that disagree are
-- reported as CORRECTED.
-- =============================================================================
CREATE TEMP TABLE member_source ON COMMIT DROP AS
SELECT lower(btrim(b.member_email))                                           AS email,
       mode() WITHIN GROUP (ORDER BY btrim(b.member_name))                    AS full_name,
       mode() WITHIN GROUP (ORDER BY nullif(btrim(b.company), ''))            AS company,
       mode() WITHIN GROUP (ORDER BY nullif(btrim(b.member_notes), ''))       AS note,
       mode() WITHIN GROUP (ORDER BY upper(btrim(b.current_plan)))            AS current_plan,
       count(*)                                                               AS booking_rows
FROM staging.bookings b
GROUP BY lower(btrim(b.member_email));
-- (mode() ignores NULLs, so one blank cell does not outvote five filled ones.)

-- AMB-03: "Freelance" means no company, so it does not become a company.
INSERT INTO company (name)
SELECT DISTINCT ms.company
FROM member_source ms
WHERE ms.company IS NOT NULL AND lower(ms.company) <> 'freelance'
ORDER BY ms.company;

-- AMB-17: Linda's note is a billing instruction. It becomes structured data
-- (invoice to the company, attention Accounts); the note itself is also kept.
UPDATE company c
SET billing_attention = 'Accounts'
FROM member_source ms
WHERE ms.company = c.name
  AND ms.note ILIKE '%invoice to the company%'
  AND ms.note ILIKE '%attention accounts%';

INSERT INTO member (company_id, full_name, email, invoice_to_company)
SELECT c.company_id,
       ms.full_name,
       ms.email,
       coalesce(ms.note ILIKE '%invoice to the company%', false) AND c.company_id IS NOT NULL
FROM member_source ms
LEFT JOIN company c ON c.name = ms.company
ORDER BY ms.email;

-- Rows whose member details disagree with that member's other rows (row 46).
INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'bookings.csv', 'booking_id ' || b.booking_id, 'CORRECTED',
       'Member details differ from this member''s other booking rows: '
       || concat_ws('; ',
            CASE WHEN btrim(b.member_email) <> ms.email
                 THEN format('email "%s" stored as "%s"', b.member_email, ms.email) END,
            CASE WHEN nullif(btrim(b.company), '') IS DISTINCT FROM ms.company
                 THEN format('company "%s" ignored, "%s" kept', coalesce(b.company, ''), coalesce(ms.company, '')) END,
            CASE WHEN nullif(btrim(b.member_notes), '') IS DISTINCT FROM ms.note
                 THEN 'notes differ, the note on the other rows kept' END,
            CASE WHEN btrim(b.member_name) <> ms.full_name
                 THEN format('name "%s" ignored, "%s" kept', b.member_name, ms.full_name) END)
       || '. Treated as the same member (AMB-02).',
       to_jsonb(b) - 'row_no'
FROM staging.bookings b
JOIN member_source ms ON ms.email = lower(btrim(b.member_email))
WHERE btrim(b.member_email) <> ms.email
   OR nullif(btrim(b.company), '')      IS DISTINCT FROM ms.company
   OR nullif(btrim(b.member_notes), '') IS DISTINCT FROM ms.note
   OR btrim(b.member_name) <> ms.full_name;

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT DISTINCT ON (lower(btrim(b.member_email)))
       'bookings.csv', 'booking_id ' || b.booking_id, 'CORRECTED',
       format('Company "%s" for %s is not a company. Stored as no company (AMB-03).', b.company, b.member_name),
       to_jsonb(b) - 'row_no'
FROM staging.bookings b
WHERE lower(btrim(b.company)) = 'freelance'
ORDER BY lower(btrim(b.member_email)), b.booking_id::integer;

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'bookings.csv', 'member ' || m.email, 'INFERRED',
       format('Note "%s" is a billing instruction. Recorded as invoice_to_company = true for company "%s" with billing attention "Accounts"; the note is also kept (AMB-17).',
              ms.note, c.name),
       to_jsonb(ms)
FROM member m
JOIN member_source ms ON ms.email = m.email
JOIN company c ON c.company_id = m.company_id
WHERE m.invoice_to_company;

-- AMB-04: members who appear only in invoices (Efua). The given name is taken
-- from the email address; surname and company are unknown and left out.
INSERT INTO member (full_name, email)
SELECT initcap(split_part(e.email, '@', 1)), e.email
FROM (SELECT DISTINCT lower(btrim(i.member_email)) AS email FROM staging.invoices i) e
WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.email = e.email)
ORDER BY e.email;

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'invoices.csv', 'member ' || m.email, 'INFERRED',
       format('Member appears only in invoices: no name, company or plan recorded. Name stored as "%s" (taken from the email address); surname and company unknown. Confirm with the member (AMB-04).', m.full_name),
       (SELECT jsonb_agg(to_jsonb(i) - 'row_no' ORDER BY i.row_no)
        FROM staging.invoices i WHERE lower(btrim(i.member_email)) = m.email)
FROM member m
WHERE NOT EXISTS (SELECT 1 FROM member_source ms WHERE ms.email = m.email);

-- =============================================================================
-- 4. Notes (R12): one note per distinct member note, author unknown, so the
--    legacy Manager account is recorded as author.
-- =============================================================================
INSERT INTO note (member_id, author_staff_id, body)
SELECT m.member_id,
       (SELECT staff_id FROM staff WHERE full_name = 'Manager (legacy import)'),
       ms.note
FROM member_source ms
JOIN member m ON m.email = ms.email
WHERE ms.note IS NOT NULL
ORDER BY m.member_id;

-- AMB-05: a note that the booking records contradict.
INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'bookings.csv', 'member ' || ms.email, 'OBSERVATION',
       format('Note "%s" says the member books weekly, but only %s booking(s) exist in February. Bookings were loaded as recorded; the note was kept unchanged (AMB-05).',
              ms.note, ms.booking_rows),
       to_jsonb(ms)
FROM member_source ms
WHERE ms.note ILIKE '%weekly%' AND ms.booking_rows < 4;

-- =============================================================================
-- 5. Resources (AMB-07: the inventory is exactly the resources seen)
-- =============================================================================
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM staging.bookings
               GROUP BY btrim(resource) HAVING count(DISTINCT upper(btrim(resource_type))) > 1) THEN
        RAISE EXCEPTION 'A resource appears with more than one resource_type; resolve before importing';
    END IF;
END $$;

INSERT INTO resource (name, resource_type)
SELECT btrim(b.resource), min(upper(btrim(b.resource_type)))
FROM staging.bookings b
GROUP BY btrim(b.resource)
ORDER BY btrim(b.resource);

-- =============================================================================
-- 6. Memberships: the plan history (R09, R10)
-- =============================================================================

-- 6a. Periods rebuilt from the plan-change log. The log names "Manager" as the
--     person who made the changes, so these rows are attributed to the legacy
--     Manager account in the audit trail (AMB-26). Any other name stops the import.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM staging.plan_changes WHERE btrim(changed_by) <> 'Manager') THEN
        RAISE EXCEPTION 'plan_changes.csv names someone other than "Manager"; add a legacy staff account for them first';
    END IF;
    PERFORM hub.set_actor((SELECT staff_id FROM hub.staff WHERE full_name = 'Manager (legacy import)'));
END $$;

-- For each member: before their first change they were on old_plan (from the
-- earliest known date, AMB-08); each change starts a new period on changed_on
-- (AMB-09); the last change's new_plan is still current (valid_to NULL).
INSERT INTO membership (member_id, plan_id, valid_from, valid_to)
SELECT m.member_id, p.plan_id, pr.valid_from, pr.valid_to
FROM (
    SELECT c.email, c.old_plan AS plan_code,
           coalesce(lag(c.changed_on) OVER w, DATE '2025-01-01') AS valid_from,
           c.changed_on AS valid_to
    FROM (SELECT lower(btrim(member_email)) AS email, upper(btrim(old_plan)) AS old_plan,
                 upper(btrim(new_plan)) AS new_plan, changed_on::date AS changed_on
          FROM staging.plan_changes) c
    WINDOW w AS (PARTITION BY c.email ORDER BY c.changed_on)
    UNION ALL
    (SELECT DISTINCT ON (lower(btrim(member_email)))
            lower(btrim(member_email)), upper(btrim(new_plan)), changed_on::date, NULL::date
     FROM staging.plan_changes
     ORDER BY lower(btrim(member_email)), changed_on::date DESC)
) pr
JOIN member m ON m.email = pr.email
JOIN plan p   ON p.code  = pr.plan_code;

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'plan_changes.csv', 'all rows', 'INFERRED',
       'changed_by is "Manager", a role, not a person. These plan changes are attributed to the staff account "Manager (legacy import)" (AMB-26).',
       jsonb_agg(to_jsonb(pc) - 'row_no' ORDER BY pc.row_no)
FROM staging.plan_changes pc;

-- Back to the migration account for everything else.
DO $$ BEGIN
    PERFORM hub.set_actor((SELECT staff_id FROM hub.staff WHERE full_name = 'Data Migration (system)'));
END $$;

-- The current plan in the bookings export must agree with the change log.
INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'bookings.csv', 'member ' || ms.email, 'OBSERVATION',
       format('current_plan in bookings is %s but the plan-change log ends on %s. The change log was used.', ms.current_plan, p.code),
       to_jsonb(ms)
FROM member_source ms
JOIN member m      ON m.email = ms.email
JOIN membership mb ON mb.member_id = m.member_id AND mb.valid_to IS NULL
JOIN plan p        ON p.plan_id = mb.plan_id
WHERE p.code <> ms.current_plan;

-- 6b. Members with no plan change: their current plan from the bookings export
--     has applied since the earliest known date (AMB-08).
INSERT INTO membership (member_id, plan_id, valid_from)
SELECT m.member_id, p.plan_id, DATE '2025-01-01'
FROM member_source ms
JOIN member m ON m.email = ms.email
JOIN plan p   ON p.code  = ms.current_plan
WHERE NOT EXISTS (SELECT 1 FROM membership x WHERE x.member_id = m.member_id);

-- 6c. Members with no bookings and no plan change (Efua): infer the plan from
--     the invoices, but only if every invoice matches the fee of the same single
--     plan. Otherwise no membership is created and the gap stays visible.
INSERT INTO membership (member_id, plan_id, valid_from)
SELECT m.member_id, min(pv.plan_id), DATE '2025-01-01'
FROM member m
JOIN staging.invoices i ON lower(btrim(i.member_email)) = m.email
JOIN plan_version pv    ON pv.monthly_fee = i.amount_ghs::numeric
WHERE NOT EXISTS (SELECT 1 FROM membership x WHERE x.member_id = m.member_id)
GROUP BY m.member_id, m.email
HAVING count(DISTINCT pv.plan_id) = 1
   AND count(*) = (SELECT count(*) FROM staging.invoices i2 WHERE lower(btrim(i2.member_email)) = m.email);

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'invoices.csv', 'member ' || m.email, 'INFERRED',
       format('No plan recorded. Every invoice (%s GHS) matches only the %s monthly fee, so a %s membership from 2025-01-01 was recorded (AMB-04).',
              string_agg(DISTINCT i.amount_ghs, ', '), p.code, p.code),
       jsonb_agg(to_jsonb(i) - 'row_no' ORDER BY i.row_no)
FROM member m
JOIN membership mb      ON mb.member_id = m.member_id
JOIN plan p             ON p.plan_id = mb.plan_id
JOIN staging.invoices i ON lower(btrim(i.member_email)) = m.email
WHERE NOT EXISTS (SELECT 1 FROM member_source ms WHERE ms.email = m.email)
GROUP BY m.email, p.code;

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'invoices.csv', 'all members', 'INFERRED',
       'No join or plan start dates exist. Each member''s first membership starts on 2025-01-01, the date of the earliest evidence (their January invoice). This is the earliest known date, not the date they joined (AMB-08).',
       jsonb_agg(to_jsonb(i) - 'row_no' ORDER BY i.row_no)
FROM staging.invoices i
WHERE i.month = '2025-01';

-- =============================================================================
-- 7. Bookings (R04, AMB-01)
--
-- Replayed one by one in booking_id order, which is the order rows were
-- entered (Stage 1 report 3.4). The exclusion constraint decides: a row that
-- clashes with an earlier one is refused, exactly as it would have been if the
-- constraint had existed when it was entered. Refused rows are recorded, not lost.
-- Each source row is one booked hour (AMB-18).
-- =============================================================================
DO $$
DECLARE
    r          record;
    v_starts   timestamp;
    v_conflict text;
BEGIN
    FOR r IN SELECT * FROM staging.bookings ORDER BY booking_id::integer LOOP
        v_starts := r.hour_starting::timestamp;
        BEGIN
            INSERT INTO hub.booking (member_id, resource_id, starts_at, ends_at, legacy_booking_id)
            VALUES ((SELECT member_id FROM hub.member WHERE email = lower(btrim(r.member_email))),
                    (SELECT resource_id FROM hub.resource WHERE name = btrim(r.resource)),
                    v_starts, v_starts + interval '1 hour', r.booking_id::integer);
        EXCEPTION
            WHEN exclusion_violation THEN
                SELECT string_agg(b.legacy_booking_id::text, ', ') INTO v_conflict
                FROM hub.booking b
                JOIN hub.resource res ON res.resource_id = b.resource_id
                WHERE res.name = btrim(r.resource)
                  AND b.status = 'CONFIRMED'
                  AND tsrange(b.starts_at, b.ends_at, '[)') && tsrange(v_starts, v_starts + interval '1 hour', '[)');

                INSERT INTO hub.import_issue (source_file, source_record_ref, issue_type, detail, original_row)
                VALUES ('bookings.csv', 'booking_id ' || r.booking_id, 'REJECTED',
                        format('Double booking: %s at %s is already held by booking %s, which was entered first. '
                               'Not loaded. The manager must resolve this with %s (AMB-01).',
                               btrim(r.resource), r.hour_starting, v_conflict, r.member_name),
                        to_jsonb(r) - 'row_no');
            WHEN check_violation OR not_null_violation THEN
                INSERT INTO hub.import_issue (source_file, source_record_ref, issue_type, detail, original_row)
                VALUES ('bookings.csv', 'booking_id ' || r.booking_id, 'REJECTED',
                        'Breaks a booking rule: ' || SQLERRM, to_jsonb(r) - 'row_no');
        END;
    END LOOP;
END $$;

-- =============================================================================
-- 8. Invoices (R16, AMB-13)
--
-- Each invoice is created as DRAFT with one PLAN_FEE line, then issued, then
-- marked PAID where the source says so: the same lifecycle the triggers enforce.
-- The line records the plan version in force on the issue date and the amount
-- actually charged.
-- =============================================================================
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM staging.invoices WHERE upper(btrim(status)) NOT IN ('ISSUED', 'PAID')) THEN
        RAISE EXCEPTION 'invoices.csv contains a status other than ISSUED or PAID';
    END IF;
END $$;

INSERT INTO invoice (invoice_no, member_id, billed_to_company_id, billing_month)
SELECT btrim(i.invoice_no),
       m.member_id,
       CASE WHEN m.invoice_to_company THEN m.company_id END,
       (btrim(i.month) || '-01')::date
FROM staging.invoices i
JOIN member m ON m.email = lower(btrim(i.member_email))
ORDER BY i.row_no;

-- AMB-13: issued on the last day of the billing month, charging the plan in
-- force on that day, not prorated.
INSERT INTO invoice_line (invoice_id, line_no, line_type, plan_version_id, description, quantity, unit_price)
SELECT inv.invoice_id, 1, 'PLAN_FEE', pvp.plan_version_id,
       format('%s plan monthly fee, %s', p.name, to_char(inv.billing_month, 'FMMonth YYYY')),
       1,
       s.amount_ghs::numeric
FROM invoice inv
JOIN staging.invoices s ON btrim(s.invoice_no) = inv.invoice_no
CROSS JOIN LATERAL (SELECT (inv.billing_month + interval '1 month - 1 day')::date AS issue_date) d
JOIN membership ms ON ms.member_id = inv.member_id
                  AND daterange(ms.valid_from, ms.valid_to, '[)') @> d.issue_date
JOIN plan p        ON p.plan_id = ms.plan_id
JOIN plan_version_period pvp
                   ON pvp.plan_id = ms.plan_id
                  AND d.issue_date >= pvp.effective_from
                  AND (pvp.effective_to IS NULL OR d.issue_date < pvp.effective_to);

-- Any invoice that could not be matched to a plan would have no line: stop.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM hub.invoice i
               WHERE NOT EXISTS (SELECT 1 FROM hub.invoice_line l WHERE l.invoice_id = i.invoice_id)) THEN
        RAISE EXCEPTION 'Some invoices could not be matched to a membership and plan version';
    END IF;
END $$;

-- An invoice amount that differs from the plan's fee is kept as charged, and reported.
INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'invoices.csv', s.invoice_no, 'OBSERVATION',
       format('Amount %s GHS differs from the plan version fee %s GHS. Kept as charged.', s.amount_ghs, pv.monthly_fee),
       to_jsonb(s) - 'row_no'
FROM invoice_line l
JOIN invoice inv        ON inv.invoice_id = l.invoice_id
JOIN staging.invoices s ON btrim(s.invoice_no) = inv.invoice_no
JOIN plan_version pv    ON pv.plan_version_id = l.plan_version_id
WHERE l.unit_price <> pv.monthly_fee;

UPDATE invoice
SET status = 'ISSUED',
    issued_on = (billing_month + interval '1 month - 1 day')::date;

UPDATE invoice inv
SET status = 'PAID'
FROM staging.invoices s
WHERE btrim(s.invoice_no) = inv.invoice_no
  AND upper(btrim(s.status)) = 'PAID';

INSERT INTO import_issue (source_file, source_record_ref, issue_type, detail, original_row)
SELECT 'invoices.csv', 'all rows', 'INFERRED',
       'No issue date in the source. Each invoice was recorded as issued on the last day of its billing month, charging the plan in force that day, without proration. This is the only simple rule consistent with both plan changes (AMB-13).',
       jsonb_agg(to_jsonb(s) - 'row_no' ORDER BY s.row_no)
FROM staging.invoices s;

-- =============================================================================
-- 9. Close the migration accounts: nobody can act as them from now on.
-- =============================================================================
UPDATE staff
SET is_active = false
WHERE full_name IN ('Data Migration (system)', 'Manager (legacy import)');

COMMIT;
