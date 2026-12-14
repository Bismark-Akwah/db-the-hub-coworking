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
\echo '1/6 schema'
\ir 01_schema.sql
\echo '2/6 rules and audit'
\ir 02_rules_and_audit.sql
\echo '3/6 reference data'
\ir 03_reference_data.sql
\echo '4/6 legacy data import'
\ir 04_import_legacy_data.sql
\echo '5/6 business queries'
\ir 05_business_queries.sql
\echo '6/6 improvement: monthly billing run'
\ir 07_billing_run.sql
\echo 'Build complete.'
