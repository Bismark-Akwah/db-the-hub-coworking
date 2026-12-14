# Design Rationale

This document explains **why** the database is designed the way it is. The detail behind each argument is in the stage documents linked throughout; this is the reasoning that ties them together.

| Topic | Section |
|---|---|
| How decisions were made | [1](#1-how-decisions-were-made) |
| Modelling: the entities and the alternatives rejected | [2](#2-modelling) |
| Normalisation | [3](#3-normalisation) |
| History: what was true, what was charged, who changed it | [4](#4-history) |
| Rules enforced by the database, not the application | [5](#5-integrity-belongs-in-the-database) |
| The virtual office | [6](#6-the-virtual-office-a-new-product-added-as-data) |
| Notes: PostgreSQL or a document store | [7](#7-notes-postgresql-not-a-document-store) |
| Limitations and next steps | [8](#8-limitations-and-what-i-would-do-next) |

---

## 1. How decisions were made

Every table, constraint and query traces back to a written requirement. The order of work made that possible:

1. **Investigate the data first** ([docs/01](01-source-data-investigation.md)). The exports showed what goes wrong when records live in spreadsheets: a double-booked room, a member whose name differs between rows, a plan column that always shows the *current* plan, a billing rule hidden in a free-text note, and no January bookings at all.
2. **Write requirements and an ambiguity log before any schema** ([MODEL.md](../MODEL.md) sections 1 to 3). There are 20 requirements and 30 logged ambiguities, each with the decision taken and why. The expected answers to the five questions were worked out **by hand** at this point (section 4), so the SQL could later be checked against them instead of against itself. MODEL.md was committed before the schema (`3374401` before `e442cd3`), as the brief asks.
3. **Model, then build, then prove.** Each stage ends with executed tests: 142 SQL checks and 28 Java tests in total.

**Why this order matters.** A schema designed from the data alone copies the data's mistakes. A schema designed from requirements alone breaks on real rows. Doing both, and writing the decisions down, means every design choice can be defended in review by pointing at a requirement and a piece of evidence.

---

## 2. Modelling

The full ERDs are in [MODEL.md](../MODEL.md) sections 5 to 7, and the decision table is section 6.1. The core idea: **separate things that change at different times, or for different reasons.**

| The spreadsheet had | The model has | Because |
|---|---|---|
| `current_plan` on every booking row | **member** and **membership** (member, plan, `[valid_from, valid_to)`) | A plan change overwrote the old plan, so Q4 and Q5 were unanswerable. A membership row per period keeps every past plan. |
| Plan price as a plain number | **plan** and **plan_version** (`effective_from`, fee, included hours, extra-hour fee) | Changing a price in place would silently change what every old invoice appears to have charged. |
| "Includes desk and rooms" assumed | **service** and **plan_entitlement** | What a plan includes becomes data, which is what made the virtual office a data change (section 6). |
| One row per booked hour | **booking** as a time range (`starts_at`, `ends_at`) | A 3-hour meeting is one business event, with one cancellation and one audit history. |
| Company typed on each row | **company**, referenced by member and invoice | One spelling; and an invoice keeps who was billed even if the member changes employer. |
| "Manager" in the change log | **staff** with active/legacy flags | Every change needs a real, accountable person; imported changes are honestly attributed to a legacy account (AMB-26). |
| Bad rows silently "fixed" | **import_issue** register (12 rows) | The second booking of Room A at 11:00 on 20 Feb was rejected and recorded with its original row and reason, not deleted. |

### Alternatives considered and rejected

| Alternative | Why rejected |
|---|---|
| **One row per hour, `UNIQUE (resource_id, hour)`** | It does make double booking impossible, more simply. But a booking stops being one thing: cancelling a 3-hour meeting means 3 updates that must stay in step, and "how long was this meeting?" needs grouping. The exclusion constraint gives the same guarantee for ranges. |
| **`current_plan_id` on member, plus a history table** | Two places say what the plan is, and they can disagree, which is the original problem in another form. The current plan is derived: the membership containing today. |
| **`effective_to` stored on plan_version** | Each version's end must equal the next one's start: a dependency between rows that nothing enforces. It is derived by the `plan_version_period` view instead. Memberships *do* store `valid_to`, because a member can genuinely leave and return, leaving a real gap. |
| **PostgreSQL ENUM types for statuses** | Adding a value is awkward and removing one is not supported. A `CHECK (status IN (...))` is just as strict and easy to change. |
| **`citext` for emails** | Values bound from JDBC arrive as `varchar`, so comparisons could silently become case-sensitive. A lower-case `CHECK` plus `UNIQUE` is explicit and works from every client. |

---

## 3. Normalisation

The step-by-step walk from the bookings export to Third Normal Form, with the anomalies it removes evidenced from the real rows, is in [docs/02 section 7](02-physical-design.md#7-normalisation-to-third-normal-form). In short:

- **Update anomaly:** a member's name and company repeat on every booking row, and the data already disagrees with itself (Linda's row 46).
- **Insert anomaly:** a member who has never booked (Efua) cannot exist in a bookings file, yet she was invoiced 4,000 GHS.
- **Delete anomaly:** deleting a member's only booking would delete the member.

After normalisation each fact lives in exactly one place. **Calculable values are not stored** (MODEL.md 6.2): current plan, member status, invoice total and hours booked are all derived. In the spreadsheets, a stored copy of a derived value was exactly the kind of thing that went stale.

### Deliberate repetitions, and why they are not 3NF violations

| Looks like duplication | Why it is a different fact |
|---|---|
| `invoice_line.unit_price` equals the plan version's fee | It is the price **agreed on that invoice**, a snapshot. A discount or a corrected price list would make them differ, and an invoice is a legal record that must not change when reference data does. |
| `invoice.billed_to_company_id` | **Who was billed at issue**, not who the member works for now. |
| `invoice_line.line_amount` | A generated column computed by the database, so it cannot disagree with quantity and price. |

---

## 4. History

The brief asks for three things that are often confused. They are kept **separate** because they answer different questions ([MODEL.md section 2](../MODEL.md#2-history-and-audit-requirements)):

| Kind | Question | Mechanism |
|---|---|---|
| **Effective-dated business data** | What was true on a date? | `membership` periods, `plan_version` from-dates |
| **Snapshot** | What exactly did we charge? | Invoice lines copy the price and point to the plan version |
| **Audit event** | Who changed what, when, from what to what? | A trigger writes `audit_event` with old and new values and the acting staff member |

**Why not answer history questions from the audit log?** Because it would make everyday reporting depend on the accountability mechanism. Q5, "which plan on a date?", is a plain range query on `membership`. It doesn't reconstruct the past by replaying edits. Audit events are read when investigating, which is what Q4b does to name **who** recorded Zainab's plan change.

**How history is made trustworthy, not just stored:**

- **Half-open periods `[from, to)`.** On the day of a change exactly one period matches: Bright is RESIDENT on 14 January and STUDIO on the 15th, never both or neither. Tested in Q5.
- **No overlapping memberships**, by an exclusion constraint, so "the plan on a date" always has at most one answer.
- **A billed plan version is frozen** (HB020), and issued invoices are locked (HB010). Past records cannot be rewritten; corrections are new versions or voided and reissued invoices.
- **Audit is append-only** (HB030), and the actor is **required** (HB001). The trigger runs inside the database, so no client, whether Java, psql or a future app, can change audited data without leaving a record.

**What is not historised, by decision:** member contact details (name, email, company). No requirement asks for their history (AMB-27 lists bookings, prices, memberships and invoices). Invoices keep the billed-to company themselves. If needed later, adding the existing audit trigger to `member` is one line.

---

## 5. Integrity belongs in the database

The brief's central rule, that **a room or desk can never be booked twice**, is enforced by an exclusion constraint:

```sql
EXCLUDE USING gist (resource_id WITH =, tsrange(starts_at, ends_at, '[)') WITH &&)
WHERE (status = 'CONFIRMED')
```

**Why the database and not Java.** A check in application code ("is the slot free? then insert") has a gap between the check and the insert. Two staff booking at the same moment both pass the check. This was demonstrated with two real sessions in Stage 4: the second session **waited** for the first, then was refused, leaving exactly one booking. The same reasoning applies to every rule the business relies on, such as opening hours, whole hours, invoice lifecycle and the required actor. There will always be more than one client (the import ran through psql, the demo through Java), and only rules in the database apply to all of them.

Java's role is to **translate** refusals into business reasons (OVERLAP, DUPLICATE, NO_ACTOR and so on) and to use parameterised SQL so that input can never become code ([docs/05](05-java-data-access.md)).

---

## 6. The virtual office: a new product, added as data

The business plans to sell a **virtual office**: a business address and mail handling, with no desk (AMB-29).

**The design decision:** what a plan includes is not hard-coded as columns such as `has_desk`. It's a list of entitlements to services:

```
service:           DESK_ACCESS, MEETING_ROOM_ACCESS, BUSINESS_ADDRESS, MAIL_HANDLING
plan_entitlement:  (plan version, service)
```

Launching the virtual office is then **four new rows and no schema change**: a plan, a plan version (fee, 0 included room hours, an extra-hour fee), and two entitlements, BUSINESS_ADDRESS and MAIL_HANDLING. Test section B6 of [03_business_query_tests.sql](../sql/tests/03_business_query_tests.sql) does exactly this and shows the five business queries handle it correctly. For example, a member on it is listed in Q5, is never "under-using" a 0-hour allowance in Q3, and appears with 0 revenue in Q2 until invoiced.

Because entitlements belong to the **plan version**, a future change such as "virtual office now includes 2 room hours" is a new version from a date. Existing members' history and invoices stay correct.

**What is deliberately left out, and how it would be added:**

| Not built | Why | How it would be added |
|---|---|---|
| Tracking individual letters (received, forwarded) | No requirement or data (AMB-30) | A `mail_item` table referencing member; nothing in the model blocks it |
| Refusing a desk booking by a member without DESK_ACCESS | Same family as "must have a membership to book" (AMB-23): a date-dependent cross-table rule | A trigger on booking checking the entitlement of the membership held on the booking date |
| The virtual office's real price | Unknown; the test used 150 GHS as a placeholder | A plan_version row once the business sets it |

Under the billing run's existing rule, a virtual-office member who books a meeting room pays every hour at the extra-hour rate, because the allowance is 0. That follows from AMB-29 and needs no special case.

---

## 7. Notes: PostgreSQL, not a document store

The brief says notes "vary" and cover preferences and special arrangements, which invites a document database. The actual notes:

| Subject | Note |
|---|---|
| Kojo Anane | Brings a dog on Fridays (approved) |
| Linda Owusu | Invoice to the company, attention accounts |
| Naa Dedei | Prefers the window desk |
| Nii Armah | Needs a quiet room for client calls |
| Tunde Bello | Team of four, books Room B weekly |

**Decision: a `note` table in PostgreSQL**, with the subject (member **or** company, exactly one, enforced by a CHECK), author, timestamp and text body.

### Why PostgreSQL

1. **The structure around a note is fixed; only the text varies.** Every note has a subject, an author and a date. `text` holds any length, so "notes vary" is about content, not structure, and content is what a text column is for.
2. **Notes belong to members and companies, and referential integrity matters.** A foreign key guarantees a note never points at a member who doesn't exist. Deleting a member created by mistake removes their notes (`ON DELETE CASCADE`), while the author must be a real staff member (`RESTRICT`). A separate document store would have none of these guarantees; keeping it consistent with PostgreSQL would become application code.
3. **One system, one transaction, one backup.** Creating a member and their first note is one atomic transaction. Two systems would mean two backups that can be restored to different points in time, and a failure mode where the member exists but the note doesn't.
4. **Staff read notes next to member data.** "Show Tunde with his plan, bookings and notes" is one SQL join. Across two systems it's two queries stitched together in code.
5. **The volume is tiny,** and PostgreSQL can grow with it. Full-text search (`tsvector` with a GIN index) or a `jsonb` column for occasional structured extras are both available without another database.

### The more important point: rules don't belong in notes

Linda's note "Invoice to the company" is **a billing rule hidden in free text**: invoicing worked only if someone remembered to read it. The model promotes it to a structured column (`member.invoice_to_company`, AMB-17), which invoicing, Q4a and the billing run now use. The note is kept as written for the record. The rule is: **text is for people; anything the system must act on gets a column and a constraint.** "Approved" in Kojo's note is a candidate for the same treatment if pet policy ever needs enforcing.

### When a document store would be the right choice

If notes became large, unstructured and independent of everything else, for example thousands of rich documents with attachments, a different shape per document, searched and scaled separately from the core data, a document store (and object storage for files) would make sense. None of that is true here. Adding a second database would bring operational cost and consistency problems without solving anything the business has.

---

## 8. Limitations and what I would do next

Every limitation is recorded where it arises. The consolidated list:

| Limitation | Where recorded | Next step |
|---|---|---|
| Booking without an active membership is not refused (AMB-23) | docs/02 section 9 | Trigger checking the membership on the booking date; also covers desk entitlement |
| A member leaving mid-month is not billed that month (AMB-13, no proration) | docs/06 | Business decision; if proration is wanted, only `billing_preview` changes |
| January bookings are missing from the source data | docs/01 section 3.4a, docs/06 | Ask the business for the January export; the import is re-runnable |
| Member contact changes are not audited | Section 4 | Add the existing audit trigger to `member` if required |
| Opening hours fixed in a CHECK | docs/02 section 9 | Move to an `opening_hours` table if hours vary by day or site |
| Superuser can bypass triggers; one shared DB login | docs/02 section 9, docs/05 | A non-owner application role with only the needed privileges |
| No connection pool in Java | docs/05 | HikariCP behind `Database.getConnection()`; no DAO changes |
| Single site and time zone assumed (AMB-24) | MODEL.md | `site` table and `timestamptz` if The Hub opens a second location in another zone |
