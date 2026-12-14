-- =============================================================================
-- The Hub Coworking: business-rule triggers and audit trail
-- File: sql/02_rules_and_audit.sql   (run after 01_schema.sql)
--
-- Rules here cannot be written as a single-row CHECK because they depend on
-- what kind of change is happening, on other rows, or on who is acting.
--
-- Custom error codes (SQLSTATE), so the Java layer can tell them apart:
--   HB001  no acting staff member set for this transaction
--   HB002  staff member unknown or inactive
--   HB010  invoice or invoice line is locked (not DRAFT)
--   HB011  invoice status change not allowed
--   HB012  invoice has no lines and cannot be issued
--   HB020  plan version has been billed and cannot change
--   HB030  audit trail is append-only
-- =============================================================================

BEGIN;
SET LOCAL search_path = hub, public;

-- -----------------------------------------------------------------------------
-- 1. The acting staff member (R18)
--
-- The application calls  SELECT hub.set_actor(<staff_id>);  at the start of
-- each transaction that changes audited data. set_config(..., true) makes the
-- value LOCAL to the transaction: it disappears at COMMIT or ROLLBACK, so it
-- can never leak to the next user of a pooled connection.
-- -----------------------------------------------------------------------------
CREATE FUNCTION set_actor(p_staff_id integer) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM hub.staff WHERE staff_id = p_staff_id AND is_active) THEN
        RAISE EXCEPTION 'Staff member % does not exist or is inactive', p_staff_id
            USING ERRCODE = 'HB002';
    END IF;
    PERFORM set_config('hub.staff_id', p_staff_id::text, true);
END;
$$;

CREATE FUNCTION current_staff_id() RETURNS integer
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_setting text := current_setting('hub.staff_id', true);   -- true: NULL if never set
BEGIN
    IF v_setting IS NULL OR v_setting = '' THEN
        RAISE EXCEPTION 'No acting staff member: call hub.set_actor(staff_id) in this transaction before changing audited data'
            USING ERRCODE = 'HB001';
    END IF;
    RETURN v_setting::integer;
END;
$$;

-- -----------------------------------------------------------------------------
-- 2. Generic audit trigger (R11, BR11)
--
-- AFTER trigger, one row per changed row. Trigger arguments name the key
-- column(s), so one function serves every audited table. If no actor is set,
-- current_staff_id() raises, the statement fails, and the change is refused:
-- a change that cannot be attributed is not allowed to happen at all.
-- -----------------------------------------------------------------------------
CREATE FUNCTION audit_row_change() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_old jsonb;
    v_new jsonb;
    v_key text;
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN v_old := to_jsonb(OLD); END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN v_new := to_jsonb(NEW); END IF;

    -- An UPDATE that changed nothing is not an event worth recording.
    IF TG_OP = 'UPDATE' AND v_old = v_new THEN
        RETURN NULL;
    END IF;

    SELECT string_agg(coalesce(v_new, v_old) ->> k.col, ':' ORDER BY k.ord)
      INTO v_key
      FROM unnest(TG_ARGV) WITH ORDINALITY AS k(col, ord);

    INSERT INTO hub.audit_event (table_name, record_key, action, staff_id, old_values, new_values)
    VALUES (TG_TABLE_NAME, v_key, TG_OP, hub.current_staff_id(), v_old, v_new);

    RETURN NULL;   -- return value of an AFTER trigger is ignored
END;
$$;

CREATE TRIGGER booking_audit          AFTER INSERT OR UPDATE OR DELETE ON booking
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('booking_id');
CREATE TRIGGER plan_audit             AFTER INSERT OR UPDATE OR DELETE ON plan
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('plan_id');
CREATE TRIGGER plan_version_audit     AFTER INSERT OR UPDATE OR DELETE ON plan_version
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('plan_version_id');
CREATE TRIGGER plan_entitlement_audit AFTER INSERT OR UPDATE OR DELETE ON plan_entitlement
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('plan_version_id', 'service_code');
CREATE TRIGGER membership_audit       AFTER INSERT OR UPDATE OR DELETE ON membership
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('membership_id');
CREATE TRIGGER invoice_audit          AFTER INSERT OR UPDATE OR DELETE ON invoice
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('invoice_id');
CREATE TRIGGER invoice_line_audit     AFTER INSERT OR UPDATE OR DELETE ON invoice_line
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('invoice_line_id');

-- -----------------------------------------------------------------------------
-- 3. The audit trail itself cannot be edited or erased.
-- (TRUNCATE skips row triggers, so it gets its own statement-level trigger.)
-- -----------------------------------------------------------------------------
CREATE FUNCTION audit_event_append_only() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'audit_event is append-only: % is not allowed', TG_OP
        USING ERRCODE = 'HB030';
END;
$$;

CREATE TRIGGER audit_event_no_change BEFORE UPDATE OR DELETE ON audit_event
    FOR EACH ROW EXECUTE FUNCTION audit_event_append_only();
CREATE TRIGGER audit_event_no_truncate BEFORE TRUNCATE ON audit_event
    FOR EACH STATEMENT EXECUTE FUNCTION audit_event_append_only();

-- -----------------------------------------------------------------------------
-- 4. Invoice lifecycle (BR10, AMB-16)
--
--   DRAFT  -> ISSUED   (needs at least one line)
--   ISSUED -> PAID | VOID
-- New invoices start as DRAFT. Once not DRAFT, only the status may change, and
-- the invoice cannot be deleted: corrections are a VOID plus a new invoice.
-- -----------------------------------------------------------------------------
CREATE FUNCTION invoice_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status <> 'DRAFT' THEN
            RAISE EXCEPTION 'New invoices must start as DRAFT (got %)', NEW.status
                USING ERRCODE = 'HB011';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'DELETE' THEN
        IF OLD.status <> 'DRAFT' THEN
            RAISE EXCEPTION 'Invoice % is %: only DRAFT invoices can be deleted; void it instead',
                OLD.invoice_no, OLD.status USING ERRCODE = 'HB010';
        END IF;
        RETURN OLD;
    END IF;

    -- UPDATE
    IF OLD.status <> 'DRAFT' AND (to_jsonb(NEW) - 'status') <> (to_jsonb(OLD) - 'status') THEN
        RAISE EXCEPTION 'Invoice % is %: only its status can change', OLD.invoice_no, OLD.status
            USING ERRCODE = 'HB010';
    END IF;

    IF NEW.status <> OLD.status AND NOT (
           (OLD.status = 'DRAFT'  AND NEW.status = 'ISSUED')
        OR (OLD.status = 'ISSUED' AND NEW.status IN ('PAID', 'VOID'))
    ) THEN
        RAISE EXCEPTION 'Invoice % cannot move from % to %', OLD.invoice_no, OLD.status, NEW.status
            USING ERRCODE = 'HB011';
    END IF;

    IF OLD.status = 'DRAFT' AND NEW.status = 'ISSUED'
       AND NOT EXISTS (SELECT 1 FROM hub.invoice_line WHERE invoice_id = NEW.invoice_id) THEN
        RAISE EXCEPTION 'Invoice % has no lines and cannot be issued', NEW.invoice_no
            USING ERRCODE = 'HB012';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER invoice_guard BEFORE INSERT OR UPDATE OR DELETE ON invoice
    FOR EACH ROW EXECUTE FUNCTION invoice_guard();

-- Lines can only be added, changed or removed while their invoice is DRAFT.
-- When a DRAFT invoice is deleted, its lines are removed by ON DELETE CASCADE;
-- by then the parent row is gone, so a missing parent is allowed through.
CREATE FUNCTION invoice_line_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_status text;
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        SELECT status INTO v_status FROM hub.invoice WHERE invoice_id = OLD.invoice_id;
        IF v_status IS NOT NULL AND v_status <> 'DRAFT' THEN
            RAISE EXCEPTION 'Invoice % is %: its lines are locked', OLD.invoice_id, v_status
                USING ERRCODE = 'HB010';
        END IF;
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        SELECT status INTO v_status FROM hub.invoice WHERE invoice_id = NEW.invoice_id;
        IF v_status IS NOT NULL AND v_status <> 'DRAFT' THEN
            RAISE EXCEPTION 'Invoice % is %: its lines are locked', NEW.invoice_id, v_status
                USING ERRCODE = 'HB010';
        END IF;
        RETURN NEW;
    END IF;

    RETURN OLD;
END;
$$;

CREATE TRIGGER invoice_line_guard BEFORE INSERT OR UPDATE OR DELETE ON invoice_line
    FOR EACH ROW EXECUTE FUNCTION invoice_line_guard();

-- -----------------------------------------------------------------------------
-- 5. A plan version that has been billed is frozen (R15, AMB-11)
--
-- A price change is a NEW plan_version row with a later effective_from.
-- Editing a version that an invoice already points to would silently change
-- what that invoice appears to have been based on. (Deleting one is already
-- refused by the ON DELETE RESTRICT foreign key from invoice_line.)
-- -----------------------------------------------------------------------------
CREATE FUNCTION plan_version_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF to_jsonb(NEW) <> to_jsonb(OLD)
       AND EXISTS (SELECT 1 FROM hub.invoice_line WHERE plan_version_id = OLD.plan_version_id) THEN
        RAISE EXCEPTION 'Plan version % has been billed and cannot change: add a new version with a later effective_from',
            OLD.plan_version_id USING ERRCODE = 'HB020';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER plan_version_guard BEFORE UPDATE ON plan_version
    FOR EACH ROW EXECUTE FUNCTION plan_version_guard();

COMMIT;
