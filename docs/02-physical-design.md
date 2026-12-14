# Stage 4: Physical Database Design

Status: implemented and tested against PostgreSQL 17.12 in the `labdb` container.
This document explains how the logical model in [MODEL.md](../MODEL.md) became PostgreSQL tables, why each choice was made, and how the schema was verified.

| File | What it does |
|---|---|
| [sql/01_schema.sql](../sql/01_schema.sql) | Schema `hub`: 15 tables, keys, constraints, indexes, 2 derived views |
| [sql/02_rules_and_audit.sql](../sql/02_rules_and_audit.sql) | Triggers for rules a CHECK cannot express, and the audit trail |
| [sql/tests/01_constraint_tests.sql](../sql/tests/01_constraint_tests.sql) | 61 checks that try to break every rule; rolls back afterwards |

---

## 1. How to run it

The container `labdb` is published on **host port 5433** (host port 5432 belongs to a separate PostgreSQL 18 Windows service). The commands below don't use a host port at all: `docker exec` runs `psql` **inside** the container, where PostgreSQL listens on its own 5432.

Run from the project folder. The commands are identical in **CMD** and **PowerShell**:

```
docker cp sql labdb:/tmp/
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/01_schema.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/02_rules_and_audit.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/01_constraint_tests.sql
```

- `docker cp sql labdb:/tmp/` copies the `sql` folder into the container as `/tmp/sql`. Re-run it after every edit, or the container keeps the old copy.
- `-v ON_ERROR_STOP=1` makes psql stop at the first error instead of carrying on and reporting success.
- `-q` hides routine messages such as `CREATE TABLE`.

**CMD versus psql.** The lines above are typed at the Windows prompt. To type SQL yourself, open an interactive session with `docker exec -it labdb psql -U postgres -d hub_coworking`. The prompt changes to `hub_coworking=#`. From there you type SQL ending in `;`, or psql commands starting with a backslash (`\dt` lists tables, `\d booking` describes one, `\q` quits). SQL typed at the Windows prompt, or Windows commands typed at the psql prompt, will fail.

`01_schema.sql` drops and recreates the `hub` schema, so it always builds from clean. It removes only objects inside `hub`.

---

## 2. PostgreSQL-specific choices

| Choice | Used for | Why |
|---|---|---|
| `integer GENERATED ALWAYS AS IDENTITY` | Every surrogate key | SQL-standard replacement for `serial`. `ALWAYS` stops anyone typing their own key value by accident. Business identifiers (email, invoice number) stay as unique columns, because they can change or be mistyped. |
| `numeric(10,2)` | Money | Exact decimal arithmetic. `float` would store 0.1 approximately, and invoice sums could be a cedi-fraction off. |
| `timestamp` (no time zone) | `booking.starts_at`, `ends_at` | A booking is a wall-clock slot in Accra ("Monday 10:00"). The opening-hours CHECK must mean 09:00 local, whatever time zone a client session uses. Ghana is on GMT with no daylight saving, so there's nothing to convert (AMB-24). |
| `timestamptz` | `created_at`, `cancelled_at`, `changed_at` | These are real instants ("when did this happen"), so they are stored with time zone. |
| `date` with half-open ranges `[from, to)` | Memberships | "Plan changes on 2025-02-01" means the old plan ends **before** that day and the new one starts **on** it. Half-open ranges touch without overlapping. |
| `text` + `CHECK (x IN (...))` | Status and type codes | Short fixed lists. Easier to change than a PostgreSQL `ENUM` (values can't be removed from an enum), and lighter than a lookup table that would only hold a code. `service` **is** a table, because services are reference data the business will add to (virtual office). |
| `EXCLUDE USING gist` + `btree_gist` | No double booking; no overlapping memberships | See section 3. |
| `GENERATED ALWAYS AS (...) STORED` | `invoice_line.line_amount` | Calculated by the database, never typed in, so it can never disagree with quantity x price. |
| Partial unique index | One live invoice per member per month | `UNIQUE ... WHERE status <> 'VOID'` lets a voided invoice be replaced without deleting it. |
| `jsonb` | `audit_event.old_values/new_values`, `import_issue.original_row` | Only where the shape varies by source table. Business data is never stored as JSON. |
| Lower-case email + `UNIQUE` | `member.email`, `staff.email` | Makes uniqueness case-insensitive without an extension. The `citext` type was considered but rejected: JDBC sends strings as `varchar`, and comparing `citext` with `varchar` silently becomes case-sensitive. A CHECK that the value is already lower-case fails loudly instead. |
| Schema `hub` + `ALTER DATABASE ... SET search_path` | Everything | Keeps the project's objects in one namespace that can be rebuilt. psql and JDBC sessions find the tables without a prefix. |

---

## 3. Enforcing "never double-booked" (R04, BR01)

```sql
CONSTRAINT booking_no_double_booking EXCLUDE USING gist (
    resource_id WITH =,
    tsrange(starts_at, ends_at, '[)') WITH &&
) WHERE (status = 'CONFIRMED')
```

Read it as: *refuse a new row if any existing row has the **same** resource **and** an **overlapping** time range, counting only confirmed bookings.*

**Why not `UNIQUE (resource_id, starts_at)`?** That only catches two bookings that **start** at the same hour. A booking from 10:00 to 12:00 and another from 11:00 to 12:00 have different starts, but both hold 11:00. UNIQUE would accept them. Test T02 proves the exclusion constraint refuses it.

**Why `'[)'`?** The start is included and the end excluded, so 10:00-11:00 and 11:00-12:00 touch but don't overlap (test T04).

**Why `WHERE status = 'CONFIRMED'`?** A cancelled booking stays on record for disputes (R19) but must free the slot (T06a, T06b). Re-confirming it while someone else holds the slot is refused (T06c).

**Why `btree_gist`?** Range overlap (`&&`) needs a GiST index. Plain GiST does not support `=` on an integer. The `btree_gist` extension adds that, so both conditions can live in one constraint.

**Why not check availability in Java first?** Two staff members booking at the same moment would both check, both see the slot free, and both insert. That is a race condition, and it is probably how the source data got its double booking. The exclusion constraint is checked by the database at insert time, with locking. This was verified with two real concurrent sessions:

| Time | Session A | Session B |
|---|---|---|
| 0 s | `BEGIN`; inserts Race Room 10:00-11:00; holds the transaction open | |
| 2 s | | `BEGIN`; inserts the same slot: **waits**, because A might still roll back |
| 6 s | `COMMIT` | |
| 7 s | | Refused: `exclusion_violation` (23P01) |

Result: exactly one booking. To repeat this yourself, open two `docker exec -it labdb psql ...` windows, run `BEGIN; SELECT set_actor(<id>); INSERT ...;` in the first, run the same `INSERT` in the second (it hangs), then type `COMMIT;` in the first.

The same technique stops a member having two plans at once (`membership_no_overlap`, BR03, test T17b).

---

## 4. Constraint map

Every rule from MODEL.md section 8, where it lives, and the test that proves it.

| Rule | Implemented by | Tests |
|---|---|---|
| BR01 no overlapping confirmed bookings | `booking_no_double_booking` (exclusion) | T01, T02, T03b, T04, T05, T06a to T06c, concurrency run |
| BR02 whole hours, weekdays 09:00 to 17:00 | `booking_whole_hours`, `booking_within_opening_hours` | T07 to T12 |
| BR03 no overlapping memberships | `membership_no_overlap` (exclusion), `membership_period_valid` | T17a to T17d, T18 |
| BR04 email unique ignoring case | `member_email_lowercase` + `member_email_uk` | T14, T15 |
| BR05 one plan version per plan per start date | `plan_version_plan_start_uk` | T35 |
| BR06 one live invoice per member per month | `invoice_one_per_member_month` (partial unique index) | T29, T30a, T30b |
| BR07 non-negative money, positive quantities, month = 1st | CHECKs on `plan_version`, `invoice_line`, `invoice` | T21, T36 |
| BR08 invoice-to-company needs a company | `member_invoice_to_company_needs_company` | T16 |
| BR09 note about exactly one subject | `note_exactly_one_subject` using `num_nonnulls` | T19, T20 |
| BR10 issued invoices are locked | `invoice_guard`, `invoice_line_guard` triggers | T22 to T28, T31 |
| BR11 every audited change has a staff actor | `audit_row_change` + `current_staff_id()` | T41, T42, T46, T47 |
| BR12 cancelled booking has a cancellation time | `booking_cancel_time_matches_status` | T13 |
| R15 billed prices are frozen | `plan_version_guard` trigger | T32 to T34 |
| Audit is append-only | `audit_event_append_only` trigger | T43, T44 |
| Only active staff can act | `set_actor()` | T45 |

**Why some rules are triggers, not CHECKs.** A CHECK constraint sees only the row being written. "An issued invoice cannot change" depends on the **old** value of the row, and "you cannot add a line to an issued invoice" depends on **another** table. Only a trigger can see those. Every rule that could be a CHECK is a CHECK, because a CHECK is simpler and can't be bypassed by forgetting to install a trigger.

Custom error codes (`HB001` to `HB030`) are listed at the top of `02_rules_and_audit.sql`. The Java layer uses them to turn database refusals into clear messages.

---

## 5. Referential actions

Each foreign key's `ON DELETE` behaviour is a business decision, not a default.

| Child -> parent | Action | Business reason |
|---|---|---|
| member -> company | RESTRICT | A company can't vanish while people still belong to it (T39) |
| membership -> member, plan | RESTRICT | Plan history must survive (R10) |
| plan_version -> plan | RESTRICT | Price history must survive (R15) |
| plan_entitlement -> plan_version | **CASCADE** | An entitlement is part of a version's definition and means nothing without it. Billed versions can't be deleted anyway (RESTRICT from invoice_line). |
| plan_entitlement -> service | RESTRICT | Retiring a service must not silently change what plans include |
| booking -> member, resource | RESTRICT | Bookings are evidence in disputes (T37, T38). Rooms are retired with `is_active = false`, never deleted. |
| invoice -> member, company | RESTRICT | Invoices are financial records |
| invoice_line -> invoice | **CASCADE** | Lines are part of their invoice. The `invoice_guard` trigger only lets **DRAFT** invoices be deleted, so this can never remove a line from an issued invoice (T27, T31). |
| invoice_line -> plan_version | RESTRICT | A version that has been billed must never disappear |
| note -> member, company | **CASCADE** | A note belongs to its subject. Only a member created by mistake (no bookings or invoices) can be deleted at all, and their notes go with them (T40a to T40c). |
| note -> staff, audit_event -> staff | RESTRICT | Staff are deactivated, never deleted, so the author and actor stay known |

`ON UPDATE` stays at the default (NO ACTION): identity keys never change.

---

## 6. The audit mechanism (R11, R18)

The brief has three different needs, so there are three different structures (MODEL.md section 2):

- **Historical versions** (`membership`, `plan_version`): business facts with dates, read by everyday queries such as Q5.
- **Snapshots** (`invoice_line.unit_price`, `invoice.billed_to_company_id`): what an invoice charged and to whom, frozen at issue.
- **Audit events** (`audit_event`): who changed which row, when, and its values before and after. Read when investigating.

**How the actor is known.** The application starts each changing transaction with `SELECT hub.set_actor(<staff_id>)`. This stores the staff id in a setting that is **local to the transaction**. The audit trigger reads it for every row changed. If it is missing, the trigger raises `HB001` and the change is refused (T46, T47). An unattributed change cannot happen, which answers the brief's "who changed it" directly. Because the setting is transaction-local, it can never leak into the next transaction on a reused connection.

**What is audited:** `booking`, `plan`, `plan_version`, `plan_entitlement`, `membership`, `invoice`, `invoice_line`. The brief names bookings and prices; memberships and invoices are included because they drive billing disputes (AMB-27).

**Protecting the trail.** Triggers block `UPDATE`, `DELETE` and `TRUNCATE` on `audit_event` (T43, T44). Limitation: a database superuser can disable triggers. In production, the application would connect as a role that does not own the tables. This lab connects as `postgres`, which is noted as a known limitation.

---

## 7. Normalisation to Third Normal Form

### 7.1 Starting point: the bookings export as one table

```
bookings(booking_id, member_name, company, member_email, current_plan,
         resource, resource_type, hour_starting, member_notes)
```

with `plans(plan, monthly_fee_ghs, included_room_hours, extra_room_hour_ghs)` and `invoices(invoice_no, member_email, month, amount_ghs, status)` alongside.

### 7.2 The anomalies this causes, with evidence from the data

| Anomaly | Meaning | Evidence |
|---|---|---|
| **Update** | One fact stored many times; changing it means changing every copy, and a missed copy contradicts the rest | Linda's email, company and notes are copied onto 6 rows. Row 46 has a different email case, no company and no notes. |
| **Insert** | A fact can't be recorded until an unrelated fact exists | Efua has no bookings, so the bookings file has nowhere to hold her name, company or plan. A new room can't appear until someone books it. |
| **Delete** | Deleting one fact destroys another | Tunde Bello has one booking. Deleting it would erase all record of his company, plan and note. |
| **Overwrite** | History replaced by the current value | `current_plan` was overwritten, so Zainab's February bookings no longer show she was on RESIDENT in January. |

### 7.3 First Normal Form: atomic values, no repeating groups, a key

The export is already "one row per booked hour", so each cell holds one value and `booking_id` identifies each row. The repeating group was "the hours of a booking"; the export flattened it into rows. In the new design a booking is a time range, so a 3-hour meeting is one row, not three (AMB-18).

### 7.4 Second Normal Form: no partial dependencies

A partial dependency is an attribute that depends on only **part** of a composite key. It can only happen when the key has more than one column.

- The export's key is the single column `booking_id`, so it is trivially in 2NF. Its problems are transitive (7.5).
- In the new design, the composite keys show why 2NF matters:
  - `invoice_line` has the natural key `(invoice_id, line_no)`. Putting `member_id` or `billing_month` on the line would make them depend on `invoice_id` alone, a partial dependency. They live on `invoice` instead.
  - `plan_entitlement (plan_version_id, service_code)` has no non-key attributes, so nothing can depend on part of it.

### 7.5 Third Normal Form: no transitive dependencies

A transitive dependency is `key -> A -> B`: B depends on the key only through another non-key attribute A. Each one found in the source, and where it went:

| Transitive dependency in the source | Resolution |
|---|---|
| `booking_id -> member_email -> member_name, company, member_notes` | `member` table; notes in `note`; booking keeps only `member_id` |
| `member_email -> company` (company is a fact about the member's employer) | `company` table, referenced by `member.company_id` |
| `booking_id -> member_email -> current_plan` | `membership(member_id, plan_id, valid_from, valid_to)`; time-dependent, so not a member column |
| `current_plan -> monthly_fee, included_room_hours, extra_room_hour_ghs` | `plan` + `plan_version`, because prices also depend on **date** |
| `booking_id -> resource -> resource_type` | `resource` table; booking keeps only `resource_id` |
| `invoice_no -> member_email -> member details` | `invoice.member_id` references `member` |
| `invoice_no -> amount` (amount really depends on what was charged) | `invoice_line` rows; total derived in `invoice_summary` |

Result: in every table, each non-key attribute depends on **the key, the whole key, and nothing but the key**. Every table also has one business responsibility (MODEL.md section 5).

### 7.6 Deliberate, defended choices

| Choice | Is it a 3NF problem? |
|---|---|
| `invoice_line.unit_price` copies the plan version's fee | No. It records the **price agreed on that invoice**, a separate fact from "the list price of the version". They are equal today, but a discount or correction would make them differ. An invoice is a legal record and must not change because reference data changed. |
| `invoice.billed_to_company_id` when member already has a company | No. It records **who was billed at issue**. `member.company_id` records who they work for **now**. If Linda changes employer, her January invoice must still show Owusu & Co. |
| `invoice_line.line_amount` stored | It is a computed column, written by the database from quantity and price, so it can never disagree with them. |
| No `effective_to` on `plan_version` | Leaving it out avoids a dependency between rows (one version's end must equal the next one's start). It is derived in the view `plan_version_period`. |

---

## 8. Indexes

PostgreSQL automatically indexes primary keys, unique constraints and exclusion constraints, but **not** foreign key columns. Without an index on a foreign key, each join and each `ON DELETE RESTRICT` check scans the whole child table. `01_schema.sql` adds an index on each foreign key not already covered, plus `audit_event (table_name, record_key, changed_at)` for "show me the history of booking 12". The data volume here is tiny, but the schema is designed for a business that will keep growing.

---

## 9. Known limitations (recorded, not hidden)

| Limitation | Why accepted |
|---|---|
| "A member must have an active membership to book" is not enforced (AMB-23) | It needs a cross-table, date-dependent trigger; the cost is not justified for this lab. |
| A superuser can bypass triggers | Production would use a non-owner application role. |
| Opening hours are fixed in a CHECK | If The Hub changes its hours, the constraint is altered. Hours stored as data would be more flexible but are not needed yet. |
| Identity sequences skip numbers after rolled-back tests | Normal PostgreSQL behaviour; keys are identifiers, not counters. |
