-- =============================================================================
-- The Hub Coworking: import reconciliation
-- File: sql/tests/02_import_reconciliation.sql   (run after build_all.sql)
--
-- Proves the import is complete and faithful:
--   * every source row is either loaded or recorded in import_issue
--   * money and counts agree with the CSV files
--   * history, notes, billing and audit came through as designed
-- Read-only: runs in a transaction that is rolled back.
-- =============================================================================

\set ON_ERROR_STOP on
\o /dev/null
SET client_min_messages = notice;
SET search_path = hub, public;
\ir test_helpers.sql

BEGIN;

SELECT pg_temp.section('--- Every source row is accounted for ---');

SELECT pg_temp.expect_true('R01 bookings.csv: 46 rows = 45 loaded + 1 rejected',
    (SELECT count(*) FROM staging.bookings) = 46
    AND (SELECT count(*) FROM booking WHERE legacy_booking_id IS NOT NULL) = 45
    AND (SELECT count(*) FROM import_issue WHERE source_file = 'bookings.csv' AND issue_type = 'REJECTED') = 1);

SELECT pg_temp.expect_true('R02 every source booking_id is loaded or rejected, none lost',
    NOT EXISTS (
        SELECT 1 FROM staging.bookings s
        WHERE NOT EXISTS (SELECT 1 FROM booking b WHERE b.legacy_booking_id = s.booking_id::integer)
          AND NOT EXISTS (SELECT 1 FROM import_issue i
                          WHERE i.issue_type = 'REJECTED' AND i.source_record_ref = 'booking_id ' || s.booking_id)));

SELECT pg_temp.expect_true('R03 the rejected booking is 45, refused because 44 holds Room A',
    EXISTS (SELECT 1 FROM import_issue
            WHERE issue_type = 'REJECTED' AND source_record_ref = 'booking_id 45'
              AND detail LIKE '%Room A%' AND detail LIKE '%booking 44%'
              AND original_row ->> 'member_name' = 'Zainab Musah'));

SELECT pg_temp.expect_true('R04 invoices.csv: 16 rows = 16 invoices, each with one line',
    (SELECT count(*) FROM staging.invoices) = 16
    AND (SELECT count(*) FROM invoice) = 16
    AND (SELECT count(*) FROM invoice_line) = 16);

SELECT pg_temp.expect_true('R05 plans.csv: 3 plans, 3 versions; plan_changes.csv: 2 closed periods',
    (SELECT count(*) FROM plan) = 3
    AND (SELECT count(*) FROM plan_version) = 3
    AND (SELECT count(*) FROM membership WHERE valid_to IS NOT NULL) = 2);

SELECT pg_temp.expect_true('R06 8 members, 5 companies (no "Freelance"), 5 resources (2 rooms, 3 desks)',
    (SELECT count(*) FROM member) = 8
    AND (SELECT count(*) FROM company) = 5
    AND NOT EXISTS (SELECT 1 FROM company WHERE lower(name) = 'freelance')
    AND (SELECT count(*) FROM resource WHERE resource_type = 'ROOM') = 2
    AND (SELECT count(*) FROM resource WHERE resource_type = 'DESK') = 3);

SELECT pg_temp.section('--- Money agrees with the source ---');

SELECT pg_temp.expect_true('R07 each invoice total equals its amount_ghs in invoices.csv',
    NOT EXISTS (SELECT 1 FROM invoice_summary v
                JOIN staging.invoices s ON s.invoice_no = v.invoice_no
                WHERE v.total_amount <> s.amount_ghs::numeric));

SELECT pg_temp.expect_true('R08 January total 8,200 GHS; February total 7,600 GHS',
    (SELECT sum(total_amount) FROM invoice_summary WHERE billing_month = '2025-01-01') = 8200
    AND (SELECT sum(total_amount) FROM invoice_summary WHERE billing_month = '2025-02-01') = 7600);

SELECT pg_temp.expect_true('R09 statuses match: January PAID, February ISSUED, issued on the month''s last day',
    NOT EXISTS (SELECT 1 FROM invoice i JOIN staging.invoices s ON s.invoice_no = i.invoice_no
                WHERE i.status <> upper(s.status)
                   OR i.issued_on <> (i.billing_month + interval '1 month - 1 day')::date));

SELECT pg_temp.expect_true('R10 every charged price equals the fee of the plan version on the line',
    NOT EXISTS (SELECT 1 FROM invoice_line l JOIN plan_version pv USING (plan_version_id)
                WHERE l.unit_price <> pv.monthly_fee));

SELECT pg_temp.section('--- Plan history ---');

SELECT pg_temp.expect_true('R11 Bright Asare: RESIDENT on 2025-01-10 and 2025-01-14, STUDIO from 2025-01-15 (Q5)',
    (SELECT string_agg(p.code, ',' ORDER BY d.d)
     FROM (VALUES (date '2025-01-10'), (date '2025-01-14'), (date '2025-01-15')) d(d)
     JOIN membership ms ON daterange(ms.valid_from, ms.valid_to, '[)') @> d.d
     JOIN member m ON m.member_id = ms.member_id AND m.full_name = 'Bright Asare'
     JOIN plan p ON p.plan_id = ms.plan_id) = 'RESIDENT,RESIDENT,STUDIO');

SELECT pg_temp.expect_true('R12 Zainab Musah: RESIDENT on 2025-01-31, FLEX on 2025-02-01',
    (SELECT string_agg(p.code, ',' ORDER BY d.d)
     FROM (VALUES (date '2025-01-31'), (date '2025-02-01')) d(d)
     JOIN membership ms ON daterange(ms.valid_from, ms.valid_to, '[)') @> d.d
     JOIN member m ON m.member_id = ms.member_id AND m.full_name = 'Zainab Musah'
     JOIN plan p ON p.plan_id = ms.plan_id) = 'RESIDENT,FLEX');

SELECT pg_temp.expect_true('R13 Zainab''s January invoice line is the RESIDENT version, February''s is FLEX (Q4)',
    (SELECT string_agg(p.code, ',' ORDER BY i.billing_month)
     FROM invoice i JOIN member m USING (member_id)
     JOIN invoice_line l USING (invoice_id)
     JOIN plan_version pv USING (plan_version_id)
     JOIN plan p ON p.plan_id = pv.plan_id
     WHERE m.full_name = 'Zainab Musah') = 'RESIDENT,FLEX');

SELECT pg_temp.expect_true('R14 every member has exactly one plan on every day from 2025-01-01 to 2025-02-28',
    NOT EXISTS (
        SELECT 1 FROM member m
        CROSS JOIN generate_series(date '2025-01-01', date '2025-02-28', interval '1 day') g(d)
        WHERE (SELECT count(*) FROM membership ms
               WHERE ms.member_id = m.member_id
                 AND daterange(ms.valid_from, ms.valid_to, '[)') @> g.d::date) <> 1));

SELECT pg_temp.section('--- Members, notes and billing ---');

SELECT pg_temp.expect_true('R15 Linda Owusu: one member, lower-case email, Owusu & Co, invoices billed to the company',
    (SELECT count(*) FROM member WHERE full_name = 'Linda Owusu') = 1
    AND EXISTS (SELECT 1 FROM member m JOIN company c USING (company_id)
                WHERE m.email = 'linda@owusuco.com' AND c.name = 'Owusu & Co'
                  AND m.invoice_to_company AND c.billing_attention = 'Accounts')
    AND (SELECT count(*) FROM invoice i JOIN company c ON c.company_id = i.billed_to_company_id
         WHERE c.name = 'Owusu & Co') = 2);

SELECT pg_temp.expect_true('R16 Kojo and Naa have no company ("Freelance" not stored)',
    (SELECT count(*) FROM member WHERE full_name IN ('Kojo Anane', 'Naa Dedei') AND company_id IS NULL) = 2);

SELECT pg_temp.expect_true('R17 Efua: created from invoices, STUDIO, no bookings, flagged for confirmation',
    EXISTS (SELECT 1 FROM member m
            JOIN membership ms ON ms.member_id = m.member_id AND ms.valid_to IS NULL
            JOIN plan p ON p.plan_id = ms.plan_id
            WHERE m.email = 'efua@greenghana.org' AND m.full_name = 'Efua' AND p.code = 'STUDIO'
              AND m.company_id IS NULL
              AND NOT EXISTS (SELECT 1 FROM booking b WHERE b.member_id = m.member_id))
    AND (SELECT count(*) FROM import_issue WHERE source_record_ref = 'member efua@greenghana.org') = 2);

SELECT pg_temp.expect_true('R18 five notes kept, one per member who had one, author the legacy Manager',
    (SELECT count(*) FROM note) = 5
    AND (SELECT count(DISTINCT member_id) FROM note) = 5
    AND NOT EXISTS (SELECT 1 FROM note n JOIN staff s ON s.staff_id = n.author_staff_id
                    WHERE s.full_name <> 'Manager (legacy import)'));

SELECT pg_temp.expect_true('R19 booking 46 (LINDA@...) loaded for Linda and reported as CORRECTED',
    EXISTS (SELECT 1 FROM booking b JOIN member m USING (member_id)
            WHERE b.legacy_booking_id = 46 AND m.email = 'linda@owusuco.com')
    AND EXISTS (SELECT 1 FROM import_issue WHERE source_record_ref = 'booking_id 46' AND issue_type = 'CORRECTED'));

SELECT pg_temp.section('--- Usage (preview of Q1 and Q3) ---');

SELECT pg_temp.expect_true('R20 February room hours: Room A 6, Room B 14',
    (SELECT string_agg(r.name || '=' || h.hours, ',' ORDER BY r.name)
     FROM resource r
     CROSS JOIN LATERAL (SELECT coalesce(sum(extract(epoch FROM b.ends_at - b.starts_at) / 3600), 0)::integer AS hours
                         FROM booking b
                         WHERE b.resource_id = r.resource_id AND b.status = 'CONFIRMED'
                           AND b.starts_at >= '2025-02-01' AND b.starts_at < '2025-03-01') h
     WHERE r.resource_type = 'ROOM') = 'Room A=6,Room B=14');

SELECT pg_temp.expect_true('R21 Zainab has 1 February room hour once booking 45 is rejected',
    (SELECT count(*) FROM booking b JOIN member m USING (member_id) JOIN resource r USING (resource_id)
     WHERE m.full_name = 'Zainab Musah' AND r.resource_type = 'ROOM') = 1);

SELECT pg_temp.section('--- Audit trail ---');

SELECT pg_temp.expect_true('R22 every loaded booking has an INSERT audit event by Data Migration (system)',
    NOT EXISTS (SELECT 1 FROM booking b
                WHERE b.legacy_booking_id IS NOT NULL   -- loaded ones; staff create new ones later
                  AND NOT EXISTS (SELECT 1 FROM audit_event a JOIN staff s USING (staff_id)
                                  WHERE a.table_name = 'booking' AND a.action = 'INSERT'
                                    AND a.record_key = b.booking_id::text
                                    AND s.full_name = 'Data Migration (system)')));

SELECT pg_temp.expect_true('R23 the 4 memberships from the plan-change log are attributed to Manager (legacy import)',
    (SELECT count(*) FROM audit_event a JOIN staff s USING (staff_id)
     WHERE a.table_name = 'membership' AND a.action = 'INSERT'
       AND s.full_name = 'Manager (legacy import)') = 4);

SELECT pg_temp.expect_true('R24 both migration accounts are now inactive: nobody can act as them',
    NOT EXISTS (SELECT 1 FROM staff WHERE full_name IN ('Data Migration (system)', 'Manager (legacy import)') AND is_active));

-- Show the import issue register (the hand-over list for the manager).
\o
\echo
\echo 'Import issue register:'
SELECT import_issue_id AS id, issue_type, source_file, source_record_ref AS record, left(detail, 110) AS detail
FROM import_issue
ORDER BY import_issue_id;
\o /dev/null

SELECT pg_temp.section('All reconciliation checks passed. Rolling back: nothing changed.');
ROLLBACK;
