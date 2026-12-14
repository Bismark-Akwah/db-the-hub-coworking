-- =============================================================================
-- The Hub Coworking: constraint and rule tests
-- File: sql/tests/01_constraint_tests.sql
--
-- Tries to break every business rule and checks the database refuses with the
-- expected SQLSTATE. Everything runs in ONE transaction that is ROLLED BACK at
-- the end, so the database is left exactly as it was.
--
-- Output: one "PASS" notice per test. Any failure stops the script with "FAIL".
--
-- Standard SQLSTATEs used:  23505 unique_violation   23514 check_violation
--                           23503 foreign_key_violation   23P01 exclusion_violation
-- Custom HB0xx codes are listed in 02_rules_and_audit.sql.
-- =============================================================================

\set ON_ERROR_STOP on
-- Send query result rows to nowhere; the PASS/FAIL notices still print.
\o /dev/null
SET client_min_messages = notice;
SET search_path = hub, public;

BEGIN;

-- Test helpers (temporary: they vanish with the session) ----------------------

-- Run a statement that MUST be refused with the given SQLSTATE.
CREATE FUNCTION pg_temp.expect_error(p_label text, p_state text, p_sql text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE = p_state THEN
            RAISE NOTICE 'PASS  %  [refused % : %]', p_label, SQLSTATE, SQLERRM;
            RETURN;
        END IF;
        RAISE EXCEPTION 'FAIL  %: expected SQLSTATE % but got % (%)', p_label, p_state, SQLSTATE, SQLERRM;
    END;
    RAISE EXCEPTION 'FAIL  %: statement was ACCEPTED but should have been refused', p_label;
END;
$$;

-- Run a statement that MUST succeed.
CREATE FUNCTION pg_temp.expect_ok(p_label text, p_sql text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_sql;
    RAISE NOTICE 'PASS  %  [accepted]', p_label;
EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'FAIL  %: should be accepted but got % (%)', p_label, SQLSTATE, SQLERRM;
END;
$$;

-- Check a condition.
CREATE FUNCTION pg_temp.expect_true(p_label text, p_condition boolean) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF p_condition IS NOT TRUE THEN
        RAISE EXCEPTION 'FAIL  %', p_label;
    END IF;
    RAISE NOTICE 'PASS  %', p_label;
END;
$$;

-- Print a section heading in the same stream as the PASS lines.
CREATE FUNCTION pg_temp.section(p_title text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    RAISE NOTICE '%', '';
    RAISE NOTICE '%', p_title;
END;
$$;

-- Fixtures --------------------------------------------------------------------
-- Dates: 2025-03-03 is a Monday, 2025-03-08 is a Saturday.

INSERT INTO staff (full_name, email) VALUES ('Test Staff', 'test.staff@hub.test');
INSERT INTO staff (full_name, email, is_active) VALUES ('Former Staff', 'former@hub.test', false);
SELECT set_actor((SELECT staff_id FROM staff WHERE email = 'test.staff@hub.test'));

INSERT INTO company (name, billing_attention) VALUES ('Test Co', 'Accounts');
INSERT INTO member (company_id, full_name, email)
    VALUES ((SELECT company_id FROM company WHERE name = 'Test Co'), 'Tess Ader', 'tess@hub.test');
INSERT INTO member (full_name, email) VALUES ('Theo Brew', 'theo@hub.test');

INSERT INTO plan (code, name) VALUES ('TESTPLAN', 'Test plan');
INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
    VALUES ((SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-01-01', 100, 5, 10);

INSERT INTO resource (name, resource_type) VALUES ('Test Room', 'ROOM'), ('Test Desk', 'DESK');

INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
VALUES ((SELECT member_id FROM member WHERE email = 'tess@hub.test'),
        (SELECT resource_id FROM resource WHERE name = 'Test Room'),
        '2025-03-03 10:00', '2025-03-03 12:00');     -- Tess holds Test Room 10:00-12:00

SELECT pg_temp.section('--- BR01 / R04: no double booking ---');

SELECT pg_temp.expect_error('T01 same room, same hours', '23P01', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Room'),
            '2025-03-03 10:00', '2025-03-03 11:00') $q$);

SELECT pg_temp.expect_error('T02 partial overlap 11:00-13:00', '23P01', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Room'),
            '2025-03-03 11:00', '2025-03-03 13:00') $q$);

SELECT pg_temp.expect_ok('T03a book Test Room 14:00-15:00', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Room'),
            '2025-03-03 14:00', '2025-03-03 15:00') $q$);

SELECT pg_temp.expect_error('T03b move 14:00 booking to 11:00 (occupied)', '23P01', $q$
    UPDATE booking SET starts_at = '2025-03-03 11:00', ends_at = '2025-03-03 12:00'
    WHERE starts_at = '2025-03-03 14:00'
      AND resource_id = (SELECT resource_id FROM resource WHERE name = 'Test Room') $q$);

SELECT pg_temp.expect_ok('T04 adjacent slot 12:00-13:00 is allowed', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Room'),
            '2025-03-03 12:00', '2025-03-03 13:00') $q$);

SELECT pg_temp.expect_ok('T05 same hour, different resource is allowed', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-03 10:00', '2025-03-03 11:00') $q$);

SELECT pg_temp.expect_ok('T06a cancel Tess''s 10:00-12:00 booking', $q$
    UPDATE booking SET status = 'CANCELLED', cancelled_at = now()
    WHERE starts_at = '2025-03-03 10:00'
      AND resource_id = (SELECT resource_id FROM resource WHERE name = 'Test Room') $q$);

SELECT pg_temp.expect_ok('T06b cancelled slot can be booked again', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Room'),
            '2025-03-03 10:00', '2025-03-03 11:00') $q$);

SELECT pg_temp.expect_error('T06c re-confirming the cancelled booking now clashes', '23P01', $q$
    UPDATE booking SET status = 'CONFIRMED', cancelled_at = NULL
    WHERE status = 'CANCELLED'
      AND resource_id = (SELECT resource_id FROM resource WHERE name = 'Test Room') $q$);

SELECT pg_temp.section('--- BR02 / BR12: booking shape ---');

SELECT pg_temp.expect_error('T07 starts before 09:00', '23514', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-04 08:00', '2025-03-04 09:00') $q$);

SELECT pg_temp.expect_error('T08 ends after 17:00', '23514', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-04 16:00', '2025-03-04 18:00') $q$);

SELECT pg_temp.expect_error('T09 on a Saturday', '23514', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-08 10:00', '2025-03-08 11:00') $q$);

SELECT pg_temp.expect_error('T10 not on the hour (09:30)', '23514', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-04 09:30', '2025-03-04 10:30') $q$);

SELECT pg_temp.expect_error('T11 zero-length booking', '23514', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-04 10:00', '2025-03-04 10:00') $q$);

SELECT pg_temp.expect_error('T12 runs past midnight into the next day', '23514', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-04 16:00', '2025-03-05 10:00') $q$);

SELECT pg_temp.expect_error('T13 cancelled without a cancellation time', '23514', $q$
    UPDATE booking SET status = 'CANCELLED'
    WHERE resource_id = (SELECT resource_id FROM resource WHERE name = 'Test Desk') $q$);

SELECT pg_temp.section('--- BR04 / BR08: members ---');

SELECT pg_temp.expect_error('T14 upper-case email', '23514', $q$
    INSERT INTO member (full_name, email) VALUES ('Linda Owusu', 'LINDA@owusuco.com') $q$);

SELECT pg_temp.expect_error('T15 duplicate email', '23505', $q$
    INSERT INTO member (full_name, email) VALUES ('Another Theo', 'theo@hub.test') $q$);

SELECT pg_temp.expect_error('T16 invoice to company without a company', '23514', $q$
    INSERT INTO member (full_name, email, invoice_to_company) VALUES ('No Co', 'noco@hub.test', true) $q$);

SELECT pg_temp.section('--- BR03 / R17: memberships ---');

SELECT pg_temp.expect_ok('T17a Tess on TESTPLAN from 2025-01-01, open-ended', $q$
    INSERT INTO membership (member_id, plan_id, valid_from)
    VALUES ((SELECT member_id FROM member WHERE email = 'tess@hub.test'),
            (SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-01-01') $q$);

SELECT pg_temp.expect_error('T17b overlapping second membership', '23P01', $q$
    INSERT INTO membership (member_id, plan_id, valid_from, valid_to)
    VALUES ((SELECT member_id FROM member WHERE email = 'tess@hub.test'),
            (SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-02-01', '2025-03-01') $q$);

SELECT pg_temp.expect_ok('T17c plan change: close old period on 2025-02-01', $q$
    UPDATE membership SET valid_to = '2025-02-01'
    WHERE member_id = (SELECT member_id FROM member WHERE email = 'tess@hub.test') $q$);

SELECT pg_temp.expect_ok('T17d plan change: new period starts 2025-02-01 (touching, not overlapping)', $q$
    INSERT INTO membership (member_id, plan_id, valid_from)
    VALUES ((SELECT member_id FROM member WHERE email = 'tess@hub.test'),
            (SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-02-01') $q$);

SELECT pg_temp.expect_error('T18 period that ends before it starts', '23514', $q$
    INSERT INTO membership (member_id, plan_id, valid_from, valid_to)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-02-01', '2025-01-01') $q$);

SELECT pg_temp.section('--- BR09: notes ---');

SELECT pg_temp.expect_error('T19 note about both a member and a company', '23514', $q$
    INSERT INTO note (member_id, company_id, author_staff_id, body)
    VALUES ((SELECT member_id FROM member WHERE email = 'tess@hub.test'),
            (SELECT company_id FROM company WHERE name = 'Test Co'),
            (SELECT staff_id FROM staff WHERE email = 'test.staff@hub.test'), 'x') $q$);

SELECT pg_temp.expect_error('T20 note about nobody', '23514', $q$
    INSERT INTO note (author_staff_id, body)
    VALUES ((SELECT staff_id FROM staff WHERE email = 'test.staff@hub.test'), 'x') $q$);

SELECT pg_temp.section('--- BR06 / BR07 / BR10: invoices ---');

SELECT pg_temp.expect_error('T21 billing month not the 1st', '23514', $q$
    INSERT INTO invoice (invoice_no, member_id, billing_month)
    VALUES ('T-BAD', (SELECT member_id FROM member WHERE email = 'tess@hub.test'), '2025-01-15') $q$);

SELECT pg_temp.expect_error('T22 invoice created directly as ISSUED', 'HB011', $q$
    INSERT INTO invoice (invoice_no, member_id, billing_month, issued_on, status)
    VALUES ('T-ISS', (SELECT member_id FROM member WHERE email = 'tess@hub.test'), '2025-01-01', '2025-01-31', 'ISSUED') $q$);

SELECT pg_temp.expect_ok('T23a draft invoice T-001 for January', $q$
    INSERT INTO invoice (invoice_no, member_id, billing_month)
    VALUES ('T-001', (SELECT member_id FROM member WHERE email = 'tess@hub.test'), '2025-01-01') $q$);

SELECT pg_temp.expect_error('T23b issue an invoice with no lines', 'HB012', $q$
    UPDATE invoice SET status = 'ISSUED', issued_on = '2025-01-31' WHERE invoice_no = 'T-001' $q$);

SELECT pg_temp.expect_ok('T23c add plan-fee line and issue', $q$
    WITH l AS (
        INSERT INTO invoice_line (invoice_id, line_no, line_type, plan_version_id, description, quantity, unit_price)
        VALUES ((SELECT invoice_id FROM invoice WHERE invoice_no = 'T-001'), 1, 'PLAN_FEE',
                (SELECT plan_version_id FROM plan_version pv JOIN plan p USING (plan_id) WHERE p.code = 'TESTPLAN'),
                'TESTPLAN monthly fee', 1, 100)
        RETURNING 1)
    SELECT count(*) FROM l $q$);
SELECT pg_temp.expect_ok('T23d issue T-001', $q$
    UPDATE invoice SET status = 'ISSUED', issued_on = '2025-01-31' WHERE invoice_no = 'T-001' $q$);

SELECT pg_temp.expect_true('T23e invoice_summary total is 100.00',
    (SELECT total_amount = 100 FROM invoice_summary WHERE invoice_no = 'T-001'));

SELECT pg_temp.expect_error('T24 change a line on an issued invoice', 'HB010', $q$
    UPDATE invoice_line SET unit_price = 1
    WHERE invoice_id = (SELECT invoice_id FROM invoice WHERE invoice_no = 'T-001') $q$);

SELECT pg_temp.expect_error('T25 add a line to an issued invoice', 'HB010', $q$
    INSERT INTO invoice_line (invoice_id, line_no, line_type, plan_version_id, description, quantity, unit_price)
    VALUES ((SELECT invoice_id FROM invoice WHERE invoice_no = 'T-001'), 2, 'EXTRA_ROOM_HOURS',
            (SELECT plan_version_id FROM plan_version pv JOIN plan p USING (plan_id) WHERE p.code = 'TESTPLAN'),
            'Extra room hours', 3, 10) $q$);

SELECT pg_temp.expect_error('T26 change the month of an issued invoice', 'HB010', $q$
    UPDATE invoice SET billing_month = '2025-02-01' WHERE invoice_no = 'T-001' $q$);

SELECT pg_temp.expect_error('T27 delete an issued invoice', 'HB010', $q$
    DELETE FROM invoice WHERE invoice_no = 'T-001' $q$);

SELECT pg_temp.expect_error('T28 move ISSUED back to DRAFT', 'HB011', $q$
    UPDATE invoice SET status = 'DRAFT' WHERE invoice_no = 'T-001' $q$);

SELECT pg_temp.expect_error('T29 second live invoice for the same member and month', '23505', $q$
    INSERT INTO invoice (invoice_no, member_id, billing_month)
    VALUES ('T-002', (SELECT member_id FROM member WHERE email = 'tess@hub.test'), '2025-01-01') $q$);

SELECT pg_temp.expect_ok('T30a void T-001', $q$
    UPDATE invoice SET status = 'VOID' WHERE invoice_no = 'T-001' $q$);

SELECT pg_temp.expect_ok('T30b replacement invoice allowed once the old one is void', $q$
    INSERT INTO invoice (invoice_no, member_id, billing_month)
    VALUES ('T-002', (SELECT member_id FROM member WHERE email = 'tess@hub.test'), '2025-01-01') $q$);

SELECT pg_temp.expect_ok('T31 a DRAFT invoice can be deleted (its lines cascade)', $q$
    WITH l AS (
        INSERT INTO invoice_line (invoice_id, line_no, line_type, plan_version_id, description, quantity, unit_price)
        VALUES ((SELECT invoice_id FROM invoice WHERE invoice_no = 'T-002'), 1, 'PLAN_FEE',
                (SELECT plan_version_id FROM plan_version pv JOIN plan p USING (plan_id) WHERE p.code = 'TESTPLAN'),
                'TESTPLAN monthly fee', 1, 100)
        RETURNING 1)
    SELECT count(*) FROM l $q$);
SELECT pg_temp.expect_ok('T31b delete draft T-002', $q$ DELETE FROM invoice WHERE invoice_no = 'T-002' $q$);

SELECT pg_temp.section('--- R15: billed prices are frozen ---');

SELECT pg_temp.expect_error('T32 change the fee of a billed plan version', 'HB020', $q$
    UPDATE plan_version SET monthly_fee = 120
    WHERE plan_id = (SELECT plan_id FROM plan WHERE code = 'TESTPLAN') $q$);

SELECT pg_temp.expect_ok('T33 a price change is a new version instead', $q$
    INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
    VALUES ((SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-04-01', 120, 5, 10) $q$);

SELECT pg_temp.expect_true('T34 plan_version_period derives the end of the old version (2025-04-01)',
    (SELECT effective_to = date '2025-04-01' FROM plan_version_period
     WHERE effective_from = '2025-01-01'
       AND plan_id = (SELECT plan_id FROM plan WHERE code = 'TESTPLAN')));

SELECT pg_temp.expect_error('T35 two versions of one plan starting the same day', '23505', $q$
    INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
    VALUES ((SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-04-01', 130, 5, 10) $q$);

SELECT pg_temp.expect_error('T36 negative fee', '23514', $q$
    INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
    VALUES ((SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-05-01', -1, 5, 10) $q$);

SELECT pg_temp.section('--- Referential actions ---');

SELECT pg_temp.expect_error('T37 delete a member who has bookings (RESTRICT)', '23503', $q$
    DELETE FROM member WHERE email = 'theo@hub.test' $q$);

SELECT pg_temp.expect_error('T38 delete a room that has bookings (RESTRICT)', '23503', $q$
    DELETE FROM resource WHERE name = 'Test Room' $q$);

SELECT pg_temp.expect_error('T39 delete a company that still has members (RESTRICT)', '23503', $q$
    DELETE FROM company WHERE name = 'Test Co' $q$);

SELECT pg_temp.expect_ok('T40a note about a member created by mistake', $q$
    WITH m AS (INSERT INTO member (full_name, email) VALUES ('Mistake', 'mistake@hub.test') RETURNING member_id)
    INSERT INTO note (member_id, author_staff_id, body)
    SELECT member_id, (SELECT staff_id FROM staff WHERE email = 'test.staff@hub.test'), 'typo' FROM m $q$);
SELECT pg_temp.expect_ok('T40b deleting that member removes the note (CASCADE)', $q$
    DELETE FROM member WHERE email = 'mistake@hub.test' $q$);
SELECT pg_temp.expect_true('T40c no orphan note left',
    NOT EXISTS (SELECT 1 FROM note WHERE body = 'typo'));

SELECT pg_temp.section('--- R11 / R18: audit trail ---');

SELECT pg_temp.expect_true('T41 every booking change was audited with the acting staff member',
    (SELECT count(*) FROM audit_event a
     WHERE a.table_name = 'booking'
       AND a.staff_id = (SELECT staff_id FROM staff WHERE email = 'test.staff@hub.test'))
    = (SELECT count(*) FROM booking)      -- one INSERT event per booking ...
      + 1);                              -- ... plus the cancellation UPDATE (T06a)

SELECT pg_temp.expect_true('T42 the cancellation event holds the before and after status',
    EXISTS (SELECT 1 FROM audit_event
            WHERE table_name = 'booking' AND action = 'UPDATE'
              AND old_values ->> 'status' = 'CONFIRMED'
              AND new_values ->> 'status' = 'CANCELLED'));

SELECT pg_temp.expect_error('T43 edit the audit trail', 'HB030', $q$
    UPDATE audit_event SET staff_id = staff_id $q$);

SELECT pg_temp.expect_error('T44 delete from the audit trail', 'HB030', $q$
    DELETE FROM audit_event $q$);

SELECT pg_temp.expect_error('T45 act as an inactive staff member', 'HB002', $q$
    SELECT set_actor((SELECT staff_id FROM staff WHERE email = 'former@hub.test')) $q$);

-- Remove the actor for this transaction, then try to change audited data.
SELECT set_config('hub.staff_id', '', true);

SELECT pg_temp.expect_error('T46 booking with no acting staff member is refused', 'HB001', $q$
    INSERT INTO booking (member_id, resource_id, starts_at, ends_at)
    VALUES ((SELECT member_id FROM member WHERE email = 'theo@hub.test'),
            (SELECT resource_id FROM resource WHERE name = 'Test Desk'),
            '2025-03-05 10:00', '2025-03-05 11:00') $q$);

SELECT pg_temp.expect_error('T47 price change with no acting staff member is refused', 'HB001', $q$
    INSERT INTO plan_version (plan_id, effective_from, monthly_fee, included_room_hours, extra_room_hour_fee)
    VALUES ((SELECT plan_id FROM plan WHERE code = 'TESTPLAN'), '2025-06-01', 150, 5, 10) $q$);

SELECT pg_temp.section('All tests passed. Rolling back: no test data is kept.');
ROLLBACK;
