-- =============================================================================
-- The Hub Coworking: business query tests
-- File: sql/tests/03_business_query_tests.sql   (run after build_all.sql)
--
-- Part A checks the answers on the real data against the answers worked out
-- by hand in MODEL.md section 4 BEFORE any SQL was written.
-- Part B adds edge cases the real data does not contain (a room nobody booked,
-- cancellations, multi-hour bookings, a voided invoice, a mid-month plan
-- change, a price change, a virtual-office member) and checks every query
-- still answers correctly. Everything is rolled back at the end.
-- =============================================================================

\set ON_ERROR_STOP on
\o /dev/null
SET client_min_messages = notice;
SET search_path = hub, public;
\ir test_helpers.sql

BEGIN;

-- =============================================================================
-- Part A: real data = expected answers in MODEL.md section 4
-- =============================================================================
SELECT pg_temp.section('--- A. Answers on the real data ---');

SELECT pg_temp.expect_true('A01 Q1 February: exactly the 2 rooms, Room A 6/160 = 3.75%, Room B 14/160 = 8.75%',
    (SELECT string_agg(format('%s %s/%s %s', room, booked_hours, available_hours, utilisation_pct), '; ' ORDER BY room)
     FROM room_utilisation('2025-02-01')) = 'Room A 6/160 3.75; Room B 14/160 8.75');

SELECT pg_temp.expect_true('A02 Q2: 8 members x 2 months; January 8,200, February 7,600',
    (SELECT count(*) FROM member_revenue('2025-01-01', '2025-02-01')) = 16
    AND (SELECT sum(invoiced_amount) FROM member_revenue('2025-01-01', '2025-02-01') WHERE billing_month = '2025-01-01') = 8200
    AND (SELECT sum(invoiced_amount) FROM member_revenue('2025-01-01', '2025-02-01') WHERE billing_month = '2025-02-01') = 7600);

SELECT pg_temp.expect_true('A03 Q2: Zainab 900 then 300; Efua (no bookings) 2,000 both months',
    (SELECT string_agg(invoiced_amount::text, ',' ORDER BY billing_month)
     FROM member_revenue('2025-01-01', '2025-02-01') WHERE member_name = 'Zainab Musah') = '900.00,300.00'
    AND (SELECT string_agg(invoiced_amount::text, ',' ORDER BY billing_month)
         FROM member_revenue('2025-01-01', '2025-02-01') WHERE member_name = 'Efua') = '2000.00,2000.00');

SELECT pg_temp.expect_true('A04 Q3 February: exactly the 7 expected members, used hours as in MODEL.md',
    (SELECT string_agg(format('%s %s/%s', member_name, room_hours_used, included_room_hours), '; ' ORDER BY member_name)
     FROM underused_members('2025-02-01'))
    = 'Bright Asare 4/30; Efua 0/30; Kojo Anane 2/4; Linda Owusu 5/10; Nii Armah 3/10; Tunde Bello 1/10; Zainab Musah 1/4');

SELECT pg_temp.expect_true('A05 Q3: Naa Dedei (4 of 4) is NOT under-using: "fewer than" is strict',
    NOT EXISTS (SELECT 1 FROM underused_members('2025-02-01') WHERE member_name = 'Naa Dedei'));

SELECT pg_temp.expect_true('A06 Q4a: INV-003 charged RESIDENT at 900, and she held RESIDENT on the issue date',
    (SELECT format('%s %s %s %s %s', invoice_no, plan_charged, unit_price, invoice_total, plan_held_on_issue_date)
     FROM invoice_reconstruction('INV-003')) = 'INV-003 RESIDENT 900.00 900.00 RESIDENT');

SELECT pg_temp.expect_true('A07 Q4b: INV-003 vs INV-004 is -600 because RESIDENT -> FLEX on 2025-02-01, recorded by Manager (legacy import)',
    (SELECT difference = -600 AND plan_changed_on = '2025-02-01'
            AND change_recorded_by = 'Manager (legacy import)'
            AND explanation LIKE 'Plan changed from RESIDENT % to FLEX % on 2025-02-01%'
     FROM invoice_comparison('INV-003', 'INV-004')));

SELECT pg_temp.expect_true('A08 Q4a: an invoice addressed to a company shows the company (Linda -> Owusu & Co)',
    (SELECT billed_to FROM invoice_reconstruction('INV-007')) = 'Owusu & Co');

SELECT pg_temp.expect_true('A09 Q4b: invoices of two different members are not compared',
    NOT EXISTS (SELECT 1 FROM invoice_comparison('INV-003', 'INV-001')));

SELECT pg_temp.expect_true('A10 Q5: Bright RESIDENT on 2025-01-10 and 2025-01-14, STUDIO on 2025-01-15',
    (SELECT plan_code FROM plan_on_date('2025-01-10') WHERE member_name = 'Bright Asare') = 'RESIDENT'
    AND (SELECT plan_code FROM plan_on_date('2025-01-14') WHERE member_name = 'Bright Asare') = 'RESIDENT'
    AND (SELECT plan_code FROM plan_on_date('2025-01-15') WHERE member_name = 'Bright Asare') = 'STUDIO');

SELECT pg_temp.expect_true('A11 Q5: before any recorded plan (2024-12-31) all 8 members are listed with no plan',
    (SELECT count(*) FROM plan_on_date('2024-12-31')) = 8
    AND (SELECT count(*) FROM plan_on_date('2024-12-31') WHERE plan_code IS NULL) = 8);

-- =============================================================================
-- Part B: edge cases (all rolled back)
-- =============================================================================
INSERT INTO staff (full_name, email) VALUES ('Query Tester', 'query.tester@hub.test');
SELECT set_actor((SELECT staff_id FROM staff WHERE email = 'query.tester@hub.test'));

SELECT pg_temp.section('--- B1. Q1 edge cases: unbooked room, cancellation, multi-hour, other months, desks ---');

INSERT INTO resource (name, resource_type) VALUES ('Room C', 'ROOM');      -- a room nobody books

-- cancel Bright's Room B booking on 2025-02-03 09:00 (legacy booking 1)
UPDATE booking SET status = 'CANCELLED', cancelled_at = now() WHERE legacy_booking_id = 1;

-- Kojo books Room A for TWO hours on Friday 2025-02-28
INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
VALUES ((SELECT member_id FROM member WHERE full_name = 'Kojo Anane'),
        (SELECT resource_id FROM resource WHERE name = 'Room A'),
        '2025-02-28 13:00', '2025-02-28 15:00');

-- a March booking must not count in February
INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
VALUES ((SELECT member_id FROM member WHERE full_name = 'Nii Armah'),
        (SELECT resource_id FROM resource WHERE name = 'Room A'),
        '2025-03-03 10:00', '2025-03-03 11:00');

-- a desk booking must not count as room use
INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
VALUES ((SELECT member_id FROM member WHERE full_name = 'Tunde Bello'),
        (SELECT resource_id FROM resource WHERE name = 'Desk 1'),
        '2025-02-28 10:00', '2025-02-28 11:00');

SELECT pg_temp.expect_true('B01 Room C, never booked, is listed at 0 hours and 0.00%',
    (SELECT booked_hours = 0 AND utilisation_pct = 0 FROM room_utilisation('2025-02-01') WHERE room = 'Room C'));

SELECT pg_temp.expect_true('B02 Room A counts the 2-hour booking as 2 hours (6 + 2 = 8, 5.00%)',
    (SELECT booked_hours = 8 AND utilisation_pct = 5.00 FROM room_utilisation('2025-02-01') WHERE room = 'Room A'));

SELECT pg_temp.expect_true('B03 Room B no longer counts the cancelled hour (14 - 1 = 13)',
    (SELECT booked_hours FROM room_utilisation('2025-02-01') WHERE room = 'Room B') = 13);

SELECT pg_temp.expect_true('B04 desks are never listed in room utilisation',
    NOT EXISTS (SELECT 1 FROM room_utilisation('2025-02-01') WHERE room LIKE 'Desk%'));

SELECT pg_temp.expect_true('B05 March has 21 weekdays = 168 available hours, and the March booking shows there',
    (SELECT available_hours = 168 AND booked_hours = 1 FROM room_utilisation('2025-03-01') WHERE room = 'Room A'));

SELECT pg_temp.expect_true('B06 a month with no bookings at all (April, 22 weekdays) still lists all 3 rooms at 0 of 176',
    (SELECT count(*) FILTER (WHERE booked_hours = 0 AND available_hours = 176) FROM room_utilisation('2025-04-01')) = 3);

SELECT pg_temp.section('--- B2. Q3 edge cases: cancellation, multi-hour, desks, boundary ---');

SELECT pg_temp.expect_true('B07 Bright''s cancelled hour no longer counts (4 - 1 = 3 used)',
    (SELECT room_hours_used FROM underused_members('2025-02-01') WHERE member_name = 'Bright Asare') = 3);

SELECT pg_temp.expect_true('B08 Kojo reaches 4 of 4 with the 2-hour booking and drops off the list',
    NOT EXISTS (SELECT 1 FROM underused_members('2025-02-01') WHERE member_name = 'Kojo Anane'));

SELECT pg_temp.expect_true('B09 Tunde''s desk hour does not count as a room hour (still 1)',
    (SELECT room_hours_used FROM underused_members('2025-02-01') WHERE member_name = 'Tunde Bello') = 1);

SELECT pg_temp.section('--- B3. Mid-month plan change (Linda: RESIDENT -> FLEX on 2025-02-15) ---');

UPDATE membership SET valid_to = '2025-02-15'
WHERE member_id = (SELECT member_id FROM member WHERE full_name = 'Linda Owusu') AND valid_to IS NULL;
INSERT INTO membership (member_id, plan_id, valid_from)
VALUES ((SELECT member_id FROM member WHERE full_name = 'Linda Owusu'),
        (SELECT plan_id FROM plan WHERE code = 'FLEX'), '2025-02-15');

SELECT pg_temp.expect_true('B10 Q5: Linda RESIDENT on 2025-02-14, FLEX on 2025-02-15',
    (SELECT plan_code FROM plan_on_date('2025-02-14') WHERE member_name = 'Linda Owusu') = 'RESIDENT'
    AND (SELECT plan_code FROM plan_on_date('2025-02-15') WHERE member_name = 'Linda Owusu') = 'FLEX');

SELECT pg_temp.expect_true('B11 Q3 uses the plan held on the last day (FLEX, 4 hours): 5 used, so not under-using',
    NOT EXISTS (SELECT 1 FROM underused_members('2025-02-01') WHERE member_name = 'Linda Owusu'));

SELECT pg_temp.section('--- B4. Voided and draft invoices (Zainab, February) ---');

UPDATE invoice SET status = 'VOID' WHERE invoice_no = 'INV-004';

SELECT pg_temp.expect_true('B12 Q2: a void invoice is not revenue (Zainab February 0, month total 7,300)',
    (SELECT invoiced_amount FROM member_revenue('2025-02-01', '2025-02-01') WHERE member_name = 'Zainab Musah') = 0
    AND (SELECT sum(invoiced_amount) FROM member_revenue('2025-02-01', '2025-02-01')) = 7300);

INSERT INTO invoice (invoice_no, member_id, billing_month)
VALUES ('INV-004R', (SELECT member_id FROM member WHERE full_name = 'Zainab Musah'), '2025-02-01');
INSERT INTO invoice_line (invoice_id, line_no, line_type, plan_version_id, description, quantity, unit_price)
VALUES ((SELECT invoice_id FROM invoice WHERE invoice_no = 'INV-004R'), 1, 'PLAN_FEE',
        (SELECT pv.plan_version_id FROM plan_version pv JOIN plan p USING (plan_id) WHERE p.code = 'FLEX'),
        'Flex plan monthly fee, February 2025', 1, 300);

SELECT pg_temp.expect_true('B13 Q2: a DRAFT replacement is not revenue yet (still 0)',
    (SELECT invoiced_amount FROM member_revenue('2025-02-01', '2025-02-01') WHERE member_name = 'Zainab Musah') = 0);

UPDATE invoice SET status = 'ISSUED', issued_on = '2025-02-28' WHERE invoice_no = 'INV-004R';

SELECT pg_temp.expect_true('B14 Q2: once issued it counts once (Zainab 300, month total back to 7,600, not 7,900)',
    (SELECT invoiced_amount FROM member_revenue('2025-02-01', '2025-02-01') WHERE member_name = 'Zainab Musah') = 300
    AND (SELECT sum(invoiced_amount) FROM member_revenue('2025-02-01', '2025-02-01')) = 7600);

SELECT pg_temp.section('--- B5. Price change explained by Q4b (FLEX 300 -> 350 from 2025-03-01) ---');

INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
VALUES ((SELECT plan_id FROM plan WHERE code = 'FLEX'), '2025-03-01', 350, 4, 60);

INSERT INTO invoice (invoice_no, member_id, billing_month)
VALUES ('INV-T-MAR', (SELECT member_id FROM member WHERE full_name = 'Kojo Anane'), '2025-03-01');
INSERT INTO invoice_line (invoice_id, line_no, line_type, plan_version_id, description, quantity, unit_price)
VALUES ((SELECT invoice_id FROM invoice WHERE invoice_no = 'INV-T-MAR'), 1, 'PLAN_FEE',
        (SELECT plan_version_id FROM plan_version pv JOIN plan p USING (plan_id)
         WHERE p.code = 'FLEX' AND pv.effective_from = '2025-03-01'),
        'Flex plan monthly fee, March 2025', 1, 350);
UPDATE invoice SET status = 'ISSUED', issued_on = '2025-03-31' WHERE invoice_no = 'INV-T-MAR';

SELECT pg_temp.expect_true('B15 Q5: Kojo''s FLEX costs 300 on 2025-02-28 and 350 on 2025-03-05 (terms by date)',
    (SELECT monthly_fee FROM plan_on_date('2025-02-28') WHERE member_name = 'Kojo Anane') = 300
    AND (SELECT monthly_fee FROM plan_on_date('2025-03-05') WHERE member_name = 'Kojo Anane') = 350);

SELECT pg_temp.expect_true('B16 Q4b: same plan, different version -> explained as a price change, not a plan change',
    (SELECT difference = 50 AND explanation = 'Same plan FLEX, but its monthly fee changed from 300.00 to 350.00 GHS.'
     FROM invoice_comparison('INV-006', 'INV-T-MAR')));

SELECT pg_temp.expect_true('B17 Q4a: the old February invoice still shows 300, unaffected by the new price',
    (SELECT unit_price FROM invoice_reconstruction('INV-006')) = 300);

SELECT pg_temp.section('--- B6. Virtual office: new plan, no schema change ---');

INSERT INTO plan (code, name) VALUES ('VIRTUAL_OFFICE', 'Virtual office');
INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
VALUES ((SELECT plan_id FROM plan WHERE code = 'VIRTUAL_OFFICE'), '2025-02-01', 150, 0, 60);   -- test price only
INSERT INTO plan_entitlement (plan_version_id, service_code)
SELECT pv.plan_version_id, s.code
FROM plan_version pv JOIN plan p USING (plan_id)
CROSS JOIN (VALUES ('BUSINESS_ADDRESS'), ('MAIL_HANDLING')) AS s(code)
WHERE p.code = 'VIRTUAL_OFFICE';

INSERT INTO member (full_name, email) VALUES ('Vera Test', 'vera@hub.test');
INSERT INTO membership (member_id, plan_id, valid_from)
VALUES ((SELECT member_id FROM member WHERE email = 'vera@hub.test'),
        (SELECT plan_id FROM plan WHERE code = 'VIRTUAL_OFFICE'), '2025-02-01');

SELECT pg_temp.expect_true('B18 the virtual-office plan includes address and mail but no desk access',
    (SELECT string_agg(pe.service_code, ',' ORDER BY pe.service_code)
     FROM plan_entitlement pe JOIN plan_version pv USING (plan_version_id) JOIN plan p USING (plan_id)
     WHERE p.code = 'VIRTUAL_OFFICE') = 'BUSINESS_ADDRESS,MAIL_HANDLING');

SELECT pg_temp.expect_true('B19 Q5: Vera is on VIRTUAL_OFFICE on 2025-02-10, and listed with no plan on 2025-01-10',
    (SELECT plan_code FROM plan_on_date('2025-02-10') WHERE member_name = 'Vera Test') = 'VIRTUAL_OFFICE'
    AND EXISTS (SELECT 1 FROM plan_on_date('2025-01-10') WHERE member_name = 'Vera Test' AND plan_code IS NULL));

SELECT pg_temp.expect_true('B20 Q3: a plan with 0 included room hours never counts as under-used',
    NOT EXISTS (SELECT 1 FROM underused_members('2025-02-01') WHERE member_name = 'Vera Test'));

SELECT pg_temp.expect_true('B21 Q2: a member with no invoices at all is still listed, with 0 in each month',
    (SELECT string_agg(invoiced_amount::text, ',' ORDER BY billing_month)
     FROM member_revenue('2025-01-01', '2025-02-01') WHERE member_name = 'Vera Test') = '0,0');

SELECT pg_temp.section('All business query tests passed. Rolling back: nothing changed.');
ROLLBACK;
