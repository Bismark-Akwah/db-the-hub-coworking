# Stage 5: Seed Data and Data Migration

Status: implemented and verified against PostgreSQL 17.12 in the `labdb` container.

The seed data **is** the business's own data: the four CSV exports, migrated into the new schema. No people, rooms or invoices were invented. Edge cases the source doesn't contain (a room nobody booked, a cancelled booking, a virtual-office member) are created by test scripts inside a transaction that is rolled back, so they never pollute the real data (AMB-07).

| File | What it does |
|---|---|
| [sql/03_reference_data.sql](../sql/03_reference_data.sql) | Services a plan can include; the two staff accounts the migration acts as |
| [sql/04_import_legacy_data.sql](../sql/04_import_legacy_data.sql) | Loads the CSVs into `staging`, transforms them into `hub`, records every issue |
| [sql/build_all.sql](../sql/build_all.sql) | Runs scripts 01 to 04 in order: a complete build from clean |
| [sql/tests/02_import_reconciliation.sql](../sql/tests/02_import_reconciliation.sql) | 24 checks that the import is complete and faithful, then prints the issue register |
| [sql/tests/test_helpers.sql](../sql/tests/test_helpers.sql) | Shared `expect_error`, `expect_ok`, `expect_true` helpers |

---

## 1. How to run

From the project folder, in CMD or PowerShell:

```
docker cp sql labdb:/tmp/
docker cp data labdb:/tmp/
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/build_all.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/01_constraint_tests.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/02_import_reconciliation.sql
```

`build_all.sql` drops and rebuilds schemas `hub` and `staging` every time, so it always gives the same result. Expected output ends with `Build complete.`. The test scripts end with `All tests passed` and `All reconciliation checks passed`.

---

## 2. The migration pattern

```
CSV files ──\copy──> staging (all text, unchanged) ──SQL──> hub (typed, constrained)
                                                    └──> hub.import_issue (what was not taken as-is)
```

1. **Load raw.** Each CSV is copied unchanged into a `staging` table where every column is `text`. A bad value (a mistyped date, a blank cell) can't stop the load, and the original rows stay available for tracing and reconciliation.
2. **Transform in one transaction.** Typed, validated rows are written to `hub`. If any step fails, the whole import rolls back: there is never a half-loaded database.
3. **Let the constraints decide.** Bookings are inserted one at a time **in entry order** (`booking_id`), and each insert is checked by the real exclusion constraint. Booking 45 is refused by the same rule that will protect The Hub from now on; no code says "skip row 45". If the data were different, the import would still do the right thing.
4. **Record, don't hide.** A row is either loaded as-is, loaded with a recorded correction (`CORRECTED`), completed by a recorded inference (`INFERRED`), noted (`OBSERVATION`), or refused (`REJECTED`). Each `import_issue` row holds the reason and the original CSV row(s) as JSON.
5. **Fail loudly on the unexpected.** The script stops if it meets something it has no rule for: a resource with two types, a `changed_by` other than "Manager", an invoice status other than ISSUED/PAID, or an invoice that can't be matched to a plan. A migration that silently guesses is worse than one that stops.

---

## 3. What was loaded

| Target | Rows | Source and rule |
|---|---:|---|
| plan / plan_version | 3 / 3 | `plans.csv`; versions effective from 2025-01-01 (AMB-11) |
| plan_entitlement | 6 | Each physical plan includes DESK_ACCESS and MEETING_ROOM_ACCESS: members on all three plans booked both desks and rooms |
| company | 5 | Distinct companies in bookings, excluding "Freelance" (AMB-03) |
| member | 8 | 7 from bookings (identified by lower-case email) + Efua from invoices (AMB-04) |
| note | 5 | One per member note, author "Manager (legacy import)" because the real author is unknown |
| resource | 5 | Room A, Room B, Desk 1 to 3 (AMB-07) |
| membership | 10 | 8 members; Bright and Zainab have two periods each from the plan-change log |
| booking | 45 | 46 source rows minus booking 45 (rejected) |
| invoice / invoice_line | 16 / 16 | One PLAN_FEE line each, referencing the plan version in force on the issue date (AMB-13) |
| audit_event | 123 | Every audited row the import created, with its actor |

**Who is recorded as acting.** Rows rebuilt from the plan-change log are attributed to *Manager (legacy import)*, because that log names "Manager". Everything else is attributed to *Data Migration (system)*. Both accounts are deactivated at the end, so no one can act as them afterwards (`set_actor` refuses inactive staff).

**Invoices follow the real lifecycle.** Each one is inserted as DRAFT, given its line, issued, then marked PAID where the source says so. The import goes through the same triggers as everyday use; there is no back door.

---

## 4. The import issue register

This is the hand-over list for the manager: every place where the old data could not simply be copied. Query it with `SELECT * FROM hub.import_issue;`.

| # | Type | Record | What happened |
|---|---|---|---|
| 1 | INFERRED | plans.csv, all rows | Prices recorded as effective from 2025-01-01 |
| 2 | CORRECTED | booking_id 46 | `LINDA@owusuco.com` stored lower-case; blank company and notes ignored in favour of her other 5 rows |
| 3 | CORRECTED | booking_id 3 | "Freelance" for Kojo Anane stored as no company |
| 4 | CORRECTED | booking_id 7 | "Freelance" for Naa Dedei stored as no company |
| 5 | INFERRED | Linda Owusu | Note "Invoice to the company, attention accounts" also recorded as structured billing: invoice_to_company, attention Accounts |
| 6 | INFERRED | Efua | Name "Efua" taken from her email address; surname and company unknown |
| 7 | OBSERVATION | Tunde Bello | Note says he books weekly; only 1 booking exists |
| 8 | INFERRED | plan_changes.csv | "Manager" mapped to the staff account "Manager (legacy import)" |
| 9 | INFERRED | Efua | Plan STUDIO inferred: both invoices (2,000 GHS) match only the STUDIO fee |
| 10 | INFERRED | all members | First membership starts 2025-01-01: earliest known date, not a join date |
| 11 | **REJECTED** | **booking_id 45** | **Room A, 2025-02-20 11:00 already held by booking 44, entered first. Not loaded; the manager must resolve it with Zainab Musah.** |
| 12 | INFERRED | invoices.csv, all rows | Issued on the last day of the billing month, plan in force that day, no proration |

Each entry corresponds to an entry in the ambiguity log (MODEL.md section 3), so a reviewer can follow any decision from the business question, through the assumption, to the exact rows it affected.

---

## 5. How the import was verified

`02_import_reconciliation.sql` runs 24 checks. The main ones:

- **Nothing lost.** Every one of the 46 source booking ids is either a loaded booking or a REJECTED issue (R01, R02). All 16 invoices loaded (R04).
- **Money agrees.** Each invoice total equals the CSV amount. January totals 8,200 GHS and February 7,600 GHS, the same as the source (R07, R08).
- **History is right.** Bright is RESIDENT on 2025-01-10 and STUDIO from 2025-01-15. Zainab's January invoice points at the RESIDENT version and February's at FLEX. Every member has **exactly one** plan on every day of January and February: no gaps, no overlaps (R11 to R14).
- **Data-quality fixes worked.** Linda is one member with her company and billing set; "Freelance" isn't a company; Efua exists with STUDIO and no bookings (R15 to R19).
- **Answers match MODEL.md section 4.** Room A 6 hours and Room B 14 hours in February; Zainab 1 room hour (R20, R21).
- **Audit is complete.** Every loaded booking has an INSERT event by the migration account. The 4 plan-history rows are attributed to the legacy Manager. The migration accounts are inactive (R22 to R24).

The 61 constraint tests from Stage 4 also pass on top of the loaded data, and roll back without touching it.

---

## 6. Limits of the migrated data

- `booking.created_at`, `member.created_at` and `audit_event.changed_at` show **when the import ran**, not when the original event happened. The source holds no such times. The business dates that matter (booking hour, membership periods, invoice month and issue date) come from the source.
- Notes have no original author or date. They are attributed to "Manager (legacy import)" and timestamped at import.
- `staging` keeps the raw rows. It is not part of the application, and is rebuilt on every import.
