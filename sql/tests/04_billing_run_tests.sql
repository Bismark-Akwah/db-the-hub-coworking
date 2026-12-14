-- =============================================================================
-- The Hub Coworking: billing run tests (improvement)
-- File: sql/tests/04_billing_run_tests.sql   (run after build_all.sql)
--
-- Part A proves the billing rules against history: for January and February
-- the preview must reproduce the 16 legacy invoices line for line.
-- Part B runs the generator on new months with cases history does not have:
-- extra room hours, a mid-month plan change, a price change, re-runs,
-- a corrected draft, a missing actor, and invoice numbers past 999.
-- Everything is rolled back at the end.
-- =============================================================================

\set ON_ERROR_STOP on
\o /dev/null
SET client_min_messages = notice;
SET search_path = hub, public;
\ir test_helpers.sql

BEGIN;

-- lines of the preview that do not match the recorded invoices, in either direction
CREATE FUNCTION pg_temp.preview_mismatches(p_month date) RETURNS bigint
LANGUAGE sql AS $$
    SELECT (SELECT count(*) FROM (
                SELECT member_id, billed_to_company_id, line_type, plan_version_id, quantity, unit_price
                FROM hub.billing_preview(p_month)
                EXCEPT
                SELECT i.member_id, i.billed_to_company_id, l.line_type, l.plan_version_id, l.quantity, l.unit_price
                FROM hub.invoice i JOIN hub.invoice_line l USING (invoice_id)
                WHERE i.billing_month = p_month AND i.status <> 'VOID') a)
         + (SELECT count(*) FROM (
                SELECT i.member_id, i.billed_to_company_id, l.line_type, l.plan_version_id, l.quantity, l.unit_price
                FROM hub.invoice i JOIN hub.invoice_line l USING (invoice_id)
                WHERE i.billing_month = p_month AND i.status <> 'VOID'
                EXCEPT
                SELECT member_id, billed_to_company_id, line_type, plan_version_id, quantity, unit_price
                FROM hub.billing_preview(p_month)) b)
$$;

CREATE FUNCTION pg_temp.member_id(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT member_id FROM hub.member WHERE full_name = p_name $$;

CREATE FUNCTION pg_temp.room(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT resource_id FROM hub.resource WHERE name = p_name $$;

-- =============================================================================
-- Part A: the billing rules reproduce history
-- =============================================================================
SELECT pg_temp.section('--- A. Preview against the 16 legacy invoices ---');

SELECT pg_temp.expect_true('P01 January 2025: preview = legacy invoices line for line (member, billed-to, plan version, price); total 8,200',
    pg_temp.preview_mismatches('2025-01-01') = 0
    AND (SELECT sum(line_amount) FROM billing_preview('2025-01-01')) = 8200);

SELECT pg_temp.expect_true('P02 February 2025: preview = legacy invoices line for line; total 7,600',
    pg_temp.preview_mismatches('2025-02-01') = 0
    AND (SELECT sum(line_amount) FROM billing_preview('2025-02-01')) = 7600);

SELECT pg_temp.expect_true('P03 Bright changed plan on 2025-01-15: January bills STUDIO (held on the last day), as the legacy invoice did',
    (SELECT plan_code FROM billing_preview('2025-01-01') WHERE member_name = 'Bright Asare') = 'STUDIO');

SELECT pg_temp.expect_true('P04 Naa used exactly her 4 included hours in February: no extra-hours line',
    NOT EXISTS (SELECT 1 FROM billing_preview('2025-02-01') WHERE line_type = 'EXTRA_ROOM_HOURS'));

SELECT pg_temp.expect_true('P05 the preview writes nothing (still 16 invoices)',
    (SELECT count(*) FROM invoice) = 16);

-- =============================================================================
-- Part B: running the generator
-- =============================================================================
INSERT INTO staff (full_name, email) VALUES ('Billing Tester', 'billing.tester@hub.test');
SELECT set_actor((SELECT staff_id FROM staff WHERE email = 'billing.tester@hub.test'));

SELECT pg_temp.section('--- B1. Months already invoiced ---');

SELECT pg_temp.expect_true('G01 a run for February creates nothing: every member already has an invoice',
    NOT EXISTS (SELECT 1 FROM generate_monthly_invoices('2025-02-01')));

SELECT pg_temp.section('--- B2. March 2025: extra hours, mid-month plan change ---');

-- Naa: 3 + 3 confirmed room hours = 6, 2 beyond her FLEX allowance of 4
INSERT INTO booking (member_id, resource_id, starts_at, ends_at) VALUES
    (pg_temp.member_id('Naa Dedei'), pg_temp.room('Room A'), '2025-03-03 09:00', '2025-03-03 12:00'),
    (pg_temp.member_id('Naa Dedei'), pg_temp.room('Room B'), '2025-03-04 13:00', '2025-03-04 16:00'),
    -- not counted: a desk, and a cancelled room booking
    (pg_temp.member_id('Naa Dedei'), pg_temp.room('Desk 1'), '2025-03-06 09:00', '2025-03-06 11:00');
INSERT INTO booking (member_id, resource_id, starts_at, ends_at, status, cancelled_at) VALUES
    (pg_temp.member_id('Naa Dedei'), pg_temp.room('Room A'), '2025-03-07 10:00', '2025-03-07 12:00', 'CANCELLED', now());
-- Kojo: exactly his 4 included hours
INSERT INTO booking (member_id, resource_id, starts_at, ends_at) VALUES
    (pg_temp.member_id('Kojo Anane'), pg_temp.room('Room A'), '2025-03-05 10:00', '2025-03-05 14:00');
-- Linda moves from RESIDENT to FLEX on 2025-03-15
UPDATE membership SET valid_to = '2025-03-15'
WHERE member_id = pg_temp.member_id('Linda Owusu') AND valid_to IS NULL;
INSERT INTO membership (member_id, plan_id, valid_from)
VALUES (pg_temp.member_id('Linda Owusu'), (SELECT plan_id FROM plan WHERE code = 'FLEX'), '2025-03-15');

SELECT pg_temp.expect_true('P06 preview: Naa used 6 room hours (desk and cancelled hours ignored); 2 extra at 60 = 120',
    (SELECT room_hours_used = 6 AND quantity = 2 AND unit_price = 60 AND line_amount = 120
     FROM billing_preview('2025-03-01') WHERE member_name = 'Naa Dedei' AND line_type = 'EXTRA_ROOM_HOURS'));

SELECT pg_temp.expect_true('P07 preview: Kojo used exactly 4 of 4, so no extra line',
    (SELECT count(*) FROM billing_preview('2025-03-01') WHERE member_name = 'Kojo Anane') = 1);

SELECT pg_temp.expect_true('P08 preview: Linda is billed FLEX at 300, the plan she holds on 31 March (no proration, AMB-13)',
    (SELECT plan_code = 'FLEX' AND line_amount = 300
     FROM billing_preview('2025-03-01') WHERE member_name = 'Linda Owusu'));

CREATE TEMP TABLE run_march AS SELECT * FROM generate_monthly_invoices('2025-03-01');

SELECT pg_temp.expect_true('G02 the March run creates 8 DRAFT invoices, INV-017 to INV-024 in name order, total 7,120',
    (SELECT count(*) FROM run_march) = 8
    AND (SELECT string_agg(invoice_no || ' ' || member_name, ', ' ORDER BY invoice_no) FROM run_march)
        = 'INV-017 Bright Asare, INV-018 Efua, INV-019 Kojo Anane, INV-020 Linda Owusu, '
          'INV-021 Naa Dedei, INV-022 Nii Armah, INV-023 Tunde Bello, INV-024 Zainab Musah'
    AND (SELECT sum(total_amount) FROM run_march) = 7120
    AND (SELECT count(*) FROM invoice WHERE billing_month = '2025-03-01' AND status = 'DRAFT') = 8);

SELECT pg_temp.expect_true('G03 Naa''s invoice has 2 lines: plan fee 300 + 2 extra hours at 60 = 420',
    (SELECT line_count = 2 AND total_amount = 420 FROM run_march WHERE member_name = 'Naa Dedei'));

SELECT pg_temp.expect_true('G04 Linda''s invoice is addressed to her company, Owusu & Co',
    (SELECT billed_to FROM run_march WHERE member_name = 'Linda Owusu') = 'Owusu & Co');

SELECT pg_temp.expect_true('G05 the invoices match the preview line for line',
    pg_temp.preview_mismatches('2025-03-01') = 0);

SELECT pg_temp.expect_true('G06 running March again creates nothing (safe to re-run)',
    NOT EXISTS (SELECT 1 FROM generate_monthly_invoices('2025-03-01')));

SELECT pg_temp.expect_true('G07 every generated invoice is in the audit trail, attributed to the acting staff member',
    (SELECT count(*) FROM audit_event a JOIN staff s USING (staff_id)
     WHERE a.table_name = 'invoice' AND a.action = 'INSERT'
       AND s.email = 'billing.tester@hub.test') = 8);

SELECT pg_temp.section('--- B3. Correcting a draft before issuing ---');

-- Naa disputes her 4 March booking: staff cancel it, delete her draft and re-run.
UPDATE booking SET status = 'CANCELLED', cancelled_at = now()
WHERE member_id = pg_temp.member_id('Naa Dedei') AND starts_at = '2025-03-04 13:00';
DELETE FROM invoice WHERE invoice_no = 'INV-021';
CREATE TEMP TABLE run_fix AS SELECT * FROM generate_monthly_invoices('2025-03-01');

SELECT pg_temp.expect_true('G08 the re-run only fills the gap: one new invoice, INV-025, for Naa at 300 (3 hours, no extra)',
    (SELECT count(*) FROM run_fix) = 1
    AND (SELECT invoice_no = 'INV-025' AND member_name = 'Naa Dedei' AND total_amount = 300 FROM run_fix));

SELECT pg_temp.expect_true('G09 the missing number INV-021 is explained by the audit trail: a DELETE of that draft',
    EXISTS (SELECT 1 FROM audit_event
            WHERE table_name = 'invoice' AND action = 'DELETE' AND old_values ->> 'invoice_no' = 'INV-021'));

UPDATE invoice SET status = 'ISSUED', issued_on = '2025-03-31' WHERE invoice_no = 'INV-025';

SELECT pg_temp.expect_true('G10 only issued invoices are revenue: March shows Naa 300, drafts count as 0 until issued',
    (SELECT invoiced_amount FROM member_revenue('2025-03-01', '2025-03-01') WHERE member_name = 'Naa Dedei') = 300
    AND (SELECT sum(invoiced_amount) FROM member_revenue('2025-03-01', '2025-03-01')) = 300);

SELECT pg_temp.expect_error('G11 an issued generated invoice is locked like any other',
    'HB010', $q$ UPDATE invoice_line SET unit_price = 0
               WHERE invoice_id = (SELECT invoice_id FROM invoice WHERE invoice_no = 'INV-025') $q$);

SELECT pg_temp.section('--- B4. Refusals and edge cases (April 2025) ---');

SELECT set_config('hub.staff_id', '', true);
SELECT pg_temp.expect_error('G12 with no acting staff member the run is refused (HB001)',
    'HB001', $q$ SELECT * FROM generate_monthly_invoices('2025-04-01') $q$);
SELECT pg_temp.expect_true('G13 ... and nothing was created',
    NOT EXISTS (SELECT 1 FROM invoice WHERE billing_month = '2025-04-01'));
SELECT set_actor((SELECT staff_id FROM staff WHERE email = 'billing.tester@hub.test'));

-- FLEX price rises to 350 from 15 April; a member with no plan joins
INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
VALUES ((SELECT plan_id FROM plan WHERE code = 'FLEX'), '2025-04-15', 350, 4, 60);
INSERT INTO member (full_name, email) VALUES ('Vera Test', 'vera@hub.test');
-- an existing invoice numbered 999, to test the number width
INSERT INTO invoice (invoice_no, member_id, billing_month)
VALUES ('INV-999', pg_temp.member_id('Vera Test'), '2025-01-01');

CREATE TEMP TABLE run_april AS SELECT * FROM generate_monthly_invoices('2025-04-01');

SELECT pg_temp.expect_true('G14 numbers keep growing past 999: INV-1000 to INV-1007 (not cut to INV-100)',
    (SELECT min(invoice_no) = 'INV-1000' AND max(invoice_no) = 'INV-1007' FROM run_april));

SELECT pg_temp.expect_true('G15 a member with no plan on the last day is not billed (8 invoices, no Vera)',
    (SELECT count(*) FROM run_april) = 8
    AND NOT EXISTS (SELECT 1 FROM run_april WHERE member_name = 'Vera Test'));

SELECT pg_temp.expect_true('G16 FLEX members are billed the new 350 price in force on 30 April; total 7,200',
    (SELECT sum(total_amount) FROM run_april) = 7200
    AND (SELECT bool_and(total_amount = 350) FROM run_april
         WHERE member_name IN ('Kojo Anane', 'Linda Owusu', 'Naa Dedei', 'Zainab Musah')));

SELECT pg_temp.expect_true('G17 March drafts keep the 300 price they were created with',
    (SELECT total_amount FROM run_march WHERE member_name = 'Zainab Musah') = 300
    AND (SELECT total_amount FROM invoice_summary WHERE invoice_no = 'INV-024') = 300);

SELECT pg_temp.section('All billing run tests passed. Rolling back: nothing changed.');
ROLLBACK;
