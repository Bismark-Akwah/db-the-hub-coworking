-- =============================================================================
-- The Hub Coworking: physical schema (PostgreSQL 17)
-- File: sql/01_schema.sql
--
-- Builds every table, key, constraint, index and derived view in schema "hub".
-- Re-runnable: it drops and recreates schema "hub" only. Nothing outside that
-- schema is touched. Business rules that need triggers are in 02_rules_and_audit.sql.
--
-- Rule references (BR01 ...) and ambiguity references (AMB-01 ...) point to MODEL.md.
-- =============================================================================

BEGIN;

DROP SCHEMA IF EXISTS hub CASCADE;
CREATE SCHEMA hub;

-- btree_gist lets a GiST index combine "=" on an integer column with "&&"
-- (overlaps) on a range. The no-double-booking rule needs both in one constraint.
CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;

-- New sessions on this database (psql, JDBC) find hub tables without a prefix.
ALTER DATABASE hub_coworking SET search_path = hub, public;
SET LOCAL search_path = hub, public;

-- -----------------------------------------------------------------------------
-- Staff: the people who change data. The "who" of every audit event (R18).
-- -----------------------------------------------------------------------------
CREATE TABLE staff (
    staff_id          integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name         text    NOT NULL,
    email             text,                        -- legacy accounts have none
    is_active         boolean NOT NULL DEFAULT true,
    is_legacy_account boolean NOT NULL DEFAULT false,
    CONSTRAINT staff_name_not_blank CHECK (btrim(full_name) <> ''),
    CONSTRAINT staff_email_uk       UNIQUE (email),
    CONSTRAINT staff_email_lowercase CHECK (email = lower(btrim(email)))
);
COMMENT ON TABLE staff IS 'Hub employees. Never deleted, only deactivated, so audit events keep their actor.';

-- -----------------------------------------------------------------------------
-- Company: optional employer of members; billing details; subject of notes.
-- -----------------------------------------------------------------------------
CREATE TABLE company (
    company_id        integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name              text NOT NULL,
    billing_attention text,                        -- e.g. 'Accounts' (AMB-17)
    CONSTRAINT company_name_not_blank CHECK (btrim(name) <> ''),
    CONSTRAINT company_name_uk        UNIQUE (name)
);

-- -----------------------------------------------------------------------------
-- Member: a person who uses The Hub. No plan, status or notes columns here:
-- those are history or separate facts (MODEL.md 6.2).
-- -----------------------------------------------------------------------------
CREATE TABLE member (
    member_id          integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    company_id         integer REFERENCES company ON DELETE RESTRICT,
    full_name          text    NOT NULL,
    email              text    NOT NULL,
    invoice_to_company boolean NOT NULL DEFAULT false,
    created_at         timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT member_name_not_blank CHECK (btrim(full_name) <> ''),
    -- BR04: emails are stored lower-case, so a plain UNIQUE is case-insensitive.
    CONSTRAINT member_email_lowercase CHECK (email = lower(btrim(email))),
    CONSTRAINT member_email_format    CHECK (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    CONSTRAINT member_email_uk        UNIQUE (email),
    -- BR08
    CONSTRAINT member_invoice_to_company_needs_company
        CHECK (NOT invoice_to_company OR company_id IS NOT NULL)
);

-- -----------------------------------------------------------------------------
-- Plan, plan version, service, plan entitlement (R13, R15).
-- -----------------------------------------------------------------------------
CREATE TABLE plan (
    plan_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code    text NOT NULL,
    name    text NOT NULL,
    CONSTRAINT plan_code_format CHECK (code ~ '^[A-Z][A-Z_]*$'),
    CONSTRAINT plan_code_uk     UNIQUE (code)
);

-- A version applies from effective_from until the next version of the same plan
-- starts. There is deliberately no end column: it could contradict the next
-- version's start. The end is derived in view plan_version_period.
CREATE TABLE plan_version (
    plan_version_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    plan_id             integer       NOT NULL REFERENCES plan ON DELETE RESTRICT,
    effective_from      date          NOT NULL,
    monthly_fee         numeric(10,2) NOT NULL,
    included_room_hours integer       NOT NULL,
    extra_room_hour_fee numeric(10,2) NOT NULL,
    CONSTRAINT plan_version_fee_not_negative        CHECK (monthly_fee >= 0),
    CONSTRAINT plan_version_hours_not_negative      CHECK (included_room_hours >= 0),
    CONSTRAINT plan_version_extra_fee_not_negative  CHECK (extra_room_hour_fee >= 0),
    CONSTRAINT plan_version_plan_start_uk           UNIQUE (plan_id, effective_from)   -- BR05
);

CREATE TABLE service (
    service_code text PRIMARY KEY,
    description  text NOT NULL,
    CONSTRAINT service_code_format CHECK (service_code ~ '^[A-Z][A-Z_]*$')
);

-- Resolves the many-to-many "plan version entitles to service".
CREATE TABLE plan_entitlement (
    plan_version_id integer NOT NULL REFERENCES plan_version ON DELETE CASCADE,
    service_code    text    NOT NULL REFERENCES service      ON DELETE RESTRICT,
    PRIMARY KEY (plan_version_id, service_code)
);

-- -----------------------------------------------------------------------------
-- Membership: a member on a plan for a period [valid_from, valid_to).
-- valid_to NULL means "still current". BR03: periods never overlap.
-- -----------------------------------------------------------------------------
CREATE TABLE membership (
    membership_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id     integer NOT NULL REFERENCES member ON DELETE RESTRICT,
    plan_id       integer NOT NULL REFERENCES plan   ON DELETE RESTRICT,
    valid_from    date    NOT NULL,
    valid_to      date,
    CONSTRAINT membership_period_valid CHECK (valid_to IS NULL OR valid_to > valid_from),
    CONSTRAINT membership_no_overlap EXCLUDE USING gist (
        member_id WITH =,
        daterange(valid_from, valid_to, '[)') WITH &&
    )
);

-- -----------------------------------------------------------------------------
-- Resource: bookable rooms and desks.
-- -----------------------------------------------------------------------------
CREATE TABLE resource (
    resource_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          text    NOT NULL,
    resource_type text    NOT NULL,
    is_active     boolean NOT NULL DEFAULT true,   -- retire a room, never delete it
    CONSTRAINT resource_name_uk    UNIQUE (name),
    CONSTRAINT resource_type_valid CHECK (resource_type IN ('ROOM', 'DESK'))
);

-- -----------------------------------------------------------------------------
-- Booking: one or more whole hours on one resource (AMB-18).
-- Times are local Accra wall-clock time (AMB-24), so "09:00" and "weekday"
-- mean exactly what the business means, whatever the session time zone is.
-- -----------------------------------------------------------------------------
CREATE TABLE booking (
    booking_id        integer   GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id         integer   NOT NULL REFERENCES member   ON DELETE RESTRICT,
    resource_id       integer   NOT NULL REFERENCES resource ON DELETE RESTRICT,
    starts_at         timestamp NOT NULL,
    ends_at           timestamp NOT NULL,
    status            text      NOT NULL DEFAULT 'CONFIRMED',
    created_at        timestamptz NOT NULL DEFAULT now(),
    cancelled_at      timestamptz,
    legacy_booking_id integer,                     -- row id in data/bookings.csv
    CONSTRAINT booking_legacy_id_uk UNIQUE (legacy_booking_id),
    CONSTRAINT booking_status_valid CHECK (status IN ('CONFIRMED', 'CANCELLED')),
    -- BR12
    CONSTRAINT booking_cancel_time_matches_status
        CHECK ((status = 'CANCELLED') = (cancelled_at IS NOT NULL)),
    -- BR02: whole hours, at least one hour long
    CONSTRAINT booking_whole_hours CHECK (
        starts_at = date_trunc('hour', starts_at)
        AND ends_at = date_trunc('hour', ends_at)
        AND ends_at > starts_at
    ),
    -- BR02: Monday to Friday, inside 09:00 to 17:00, same day (AMB-19)
    CONSTRAINT booking_within_opening_hours CHECK (
        extract(isodow FROM starts_at) BETWEEN 1 AND 5
        AND starts_at::time >= time '09:00'
        AND ends_at <= starts_at::date + time '17:00'
    ),
    -- BR01 / R04: no two CONFIRMED bookings of one resource may overlap.
    -- '[)' means start included, end excluded, so 10:00-11:00 and 11:00-12:00
    -- touch but do not overlap. Cancelled bookings no longer hold the slot.
    CONSTRAINT booking_no_double_booking EXCLUDE USING gist (
        resource_id WITH =,
        tsrange(starts_at, ends_at, '[)') WITH &&
    ) WHERE (status = 'CONFIRMED')
);

-- -----------------------------------------------------------------------------
-- Invoice and invoice line (R16). The total is not stored: see invoice_summary.
-- -----------------------------------------------------------------------------
CREATE TABLE invoice (
    invoice_id           integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_no           text    NOT NULL,
    member_id            integer NOT NULL REFERENCES member  ON DELETE RESTRICT,
    billed_to_company_id integer REFERENCES company ON DELETE RESTRICT,
    billing_month        date    NOT NULL,
    issued_on            date,
    status               text    NOT NULL DEFAULT 'DRAFT',
    CONSTRAINT invoice_no_uk                   UNIQUE (invoice_no),
    CONSTRAINT invoice_status_valid            CHECK (status IN ('DRAFT', 'ISSUED', 'PAID', 'VOID')),
    CONSTRAINT invoice_billing_month_first_day CHECK (extract(day FROM billing_month) = 1),   -- BR07
    CONSTRAINT invoice_issue_date_matches_status CHECK ((status = 'DRAFT') = (issued_on IS NULL)),
    CONSTRAINT invoice_issued_after_month_start  CHECK (issued_on IS NULL OR issued_on >= billing_month)
);

-- BR06: at most one invoice per member per month that is not void.
-- A partial unique index (WHERE ...) lets a voided invoice be replaced.
CREATE UNIQUE INDEX invoice_one_per_member_month
    ON invoice (member_id, billing_month)
    WHERE status <> 'VOID';

CREATE TABLE invoice_line (
    invoice_line_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_id      integer       NOT NULL REFERENCES invoice ON DELETE CASCADE,
    line_no         integer       NOT NULL,
    line_type       text          NOT NULL,
    plan_version_id integer       REFERENCES plan_version ON DELETE RESTRICT,
    description     text          NOT NULL,
    quantity        integer       NOT NULL,
    unit_price      numeric(10,2) NOT NULL,          -- snapshot of the agreed price
    line_amount     numeric(12,2) GENERATED ALWAYS AS (quantity * unit_price) STORED,
    CONSTRAINT invoice_line_no_uk          UNIQUE (invoice_id, line_no),
    CONSTRAINT invoice_line_no_positive    CHECK (line_no > 0),
    CONSTRAINT invoice_line_type_valid     CHECK (line_type IN ('PLAN_FEE', 'EXTRA_ROOM_HOURS')),
    CONSTRAINT invoice_line_quantity_positive   CHECK (quantity > 0),
    CONSTRAINT invoice_line_price_not_negative  CHECK (unit_price >= 0),
    CONSTRAINT invoice_line_description_not_blank CHECK (btrim(description) <> ''),
    CONSTRAINT invoice_line_plan_lines_need_version
        CHECK (line_type NOT IN ('PLAN_FEE', 'EXTRA_ROOM_HOURS') OR plan_version_id IS NOT NULL)
);

-- -----------------------------------------------------------------------------
-- Note: free text about exactly one member or one company (R12, BR09).
-- -----------------------------------------------------------------------------
CREATE TABLE note (
    note_id         integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id       integer REFERENCES member  ON DELETE CASCADE,
    company_id      integer REFERENCES company ON DELETE CASCADE,
    author_staff_id integer NOT NULL REFERENCES staff ON DELETE RESTRICT,
    body            text    NOT NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT note_body_not_blank      CHECK (btrim(body) <> ''),
    CONSTRAINT note_exactly_one_subject CHECK (num_nonnulls(member_id, company_id) = 1)
);

-- -----------------------------------------------------------------------------
-- Audit event: who changed which row, when, from what, to what (R11, R18).
-- Written only by triggers (02_rules_and_audit.sql). Append-only.
-- jsonb is right here: each audited table has a different shape.
-- -----------------------------------------------------------------------------
CREATE TABLE audit_event (
    audit_event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name     text    NOT NULL,
    record_key     text    NOT NULL,
    action         text    NOT NULL,
    staff_id       integer NOT NULL REFERENCES staff ON DELETE RESTRICT,
    changed_at     timestamptz NOT NULL DEFAULT now(),
    old_values     jsonb,
    new_values     jsonb,
    CONSTRAINT audit_action_valid CHECK (action IN ('INSERT', 'UPDATE', 'DELETE')),
    CONSTRAINT audit_values_match_action CHECK (
           (action = 'INSERT' AND old_values IS NULL     AND new_values IS NOT NULL)
        OR (action = 'UPDATE' AND old_values IS NOT NULL AND new_values IS NOT NULL)
        OR (action = 'DELETE' AND old_values IS NOT NULL AND new_values IS NULL)
    )
);

-- -----------------------------------------------------------------------------
-- Import issue: source rows rejected, corrected or inferred during migration
-- (R20). No foreign keys on purpose: it reports on rows that may not exist.
-- -----------------------------------------------------------------------------
CREATE TABLE import_issue (
    import_issue_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_file       text  NOT NULL,
    source_record_ref text  NOT NULL,
    issue_type        text  NOT NULL,
    detail            text  NOT NULL,
    original_row      jsonb NOT NULL,
    resolution_status text  NOT NULL DEFAULT 'OPEN',
    created_at        timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT import_issue_type_valid CHECK (issue_type IN ('REJECTED', 'CORRECTED', 'INFERRED', 'OBSERVATION')),
    CONSTRAINT import_issue_resolution_valid CHECK (resolution_status IN ('OPEN', 'RESOLVED'))
);

-- -----------------------------------------------------------------------------
-- Indexes on foreign keys and common lookups.
-- PostgreSQL indexes primary keys, unique and exclusion constraints itself,
-- but NOT foreign key columns. Without these, joins and the RESTRICT checks
-- on parent deletes would scan the whole child table.
-- -----------------------------------------------------------------------------
CREATE INDEX member_company_idx          ON member (company_id);
CREATE INDEX membership_plan_idx         ON membership (plan_id);
CREATE INDEX plan_entitlement_service_idx ON plan_entitlement (service_code);
CREATE INDEX booking_member_start_idx    ON booking (member_id, starts_at);
CREATE INDEX booking_resource_start_idx  ON booking (resource_id, starts_at);  -- includes cancelled rows
CREATE INDEX invoice_member_idx          ON invoice (member_id);
CREATE INDEX invoice_company_idx         ON invoice (billed_to_company_id);
CREATE INDEX invoice_line_version_idx    ON invoice_line (plan_version_id);
CREATE INDEX note_member_idx             ON note (member_id);
CREATE INDEX note_company_idx            ON note (company_id);
CREATE INDEX audit_event_record_idx      ON audit_event (table_name, record_key, changed_at);
CREATE INDEX audit_event_staff_idx       ON audit_event (staff_id, changed_at);

-- -----------------------------------------------------------------------------
-- Derived views: values that are calculated, never stored (MODEL.md 6.2).
-- -----------------------------------------------------------------------------

-- Each plan version with the date it stops applying (NULL = still current).
CREATE VIEW plan_version_period AS
SELECT pv.plan_version_id,
       pv.plan_id,
       pv.effective_from,
       lead(pv.effective_from) OVER (PARTITION BY pv.plan_id ORDER BY pv.effective_from) AS effective_to,
       pv.monthly_fee,
       pv.included_room_hours,
       pv.extra_room_hour_fee
FROM plan_version pv;

-- Each invoice with its total, calculated from its lines.
CREATE VIEW invoice_summary AS
SELECT i.invoice_id,
       i.invoice_no,
       i.member_id,
       i.billed_to_company_id,
       i.billing_month,
       i.issued_on,
       i.status,
       count(l.invoice_line_id)          AS line_count,
       coalesce(sum(l.line_amount), 0)   AS total_amount
FROM invoice i
LEFT JOIN invoice_line l ON l.invoice_id = i.invoice_id
GROUP BY i.invoice_id;

COMMIT;
