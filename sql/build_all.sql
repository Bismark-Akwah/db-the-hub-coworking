-- =============================================================================
-- The Hub Coworking: build the whole database from clean
-- File: sql/build_all.sql
--
-- Prerequisite (from the project folder, CMD or PowerShell):
--   docker cp sql  labdb:/tmp/
--   docker cp data labdb:/tmp/
-- Then:
--   docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/build_all.sql
--
-- Each script runs in its own transaction. \ir includes a file relative to
-- this one, so the order below is the build order.
-- =============================================================================

\set ON_ERROR_STOP on
\echo '1/4 schema'
\ir 01_schema.sql
\echo '2/4 rules and audit'
\ir 02_rules_and_audit.sql
\echo '3/4 reference data'
\ir 03_reference_data.sql
\echo '4/4 legacy data import'
\ir 04_import_legacy_data.sql
\echo 'Build complete.'
