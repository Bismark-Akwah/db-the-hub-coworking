-- =============================================================================
-- The Hub Coworking: reference data
-- File: sql/03_reference_data.sql   (run after 02_rules_and_audit.sql)
--
-- Data the business defines rather than records: the services a plan can
-- include, and the staff accounts needed to carry out the migration.
-- =============================================================================

BEGIN;
SET LOCAL search_path = hub, public;

-- Services a plan version can include (R13). Virtual office will use
-- BUSINESS_ADDRESS and MAIL_HANDLING without DESK_ACCESS (AMB-29).
INSERT INTO service (service_code, description) VALUES
    ('DESK_ACCESS',         'Use of desks, booked by the hour'),
    ('MEETING_ROOM_ACCESS', 'Use of meeting rooms, booked by the hour'),
    ('BUSINESS_ADDRESS',    'Use of The Hub''s address as the member''s business address'),
    ('MAIL_HANDLING',       'Receiving and handling post on the member''s behalf');

-- Staff accounts used by the migration (R18, AMB-26).
--  * Data Migration (system): the actor for every row the import creates.
--  * Manager (legacy import): stands for the person recorded only as "Manager"
--    in plan_changes.csv. The individual cannot be identified, so no real name
--    is invented. Marked is_legacy_account.
-- Both are switched off at the end of the import so nobody can act as them later.
INSERT INTO staff (full_name, email, is_active, is_legacy_account) VALUES
    ('Data Migration (system)', NULL, true, false),
    ('Manager (legacy import)', NULL, true, true);

COMMIT;
