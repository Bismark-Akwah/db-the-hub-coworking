-- =============================================================================
-- The Hub Coworking: shared test helpers
-- File: sql/tests/test_helpers.sql   (included by the test scripts with \ir)
--
-- Functions live in pg_temp, so they exist only for the current session.
-- A failing check raises an exception, which stops a script run with
-- ON_ERROR_STOP, so a test run can never "partly pass" unnoticed.
-- =============================================================================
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
