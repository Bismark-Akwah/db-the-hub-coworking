# Stage 1: Project and Source-Data Investigation

Status: complete, awaiting review before Stage 2 (requirements and ambiguity log).
Date of investigation: 2026-12-14. Business "today" per `BUSINESS_QUESTIONS.md`: 2025-02-28.

No tables have been created. No source file has been modified.

---

## 1. What is in the project

| File | What it is | Notes |
|---|---|---|
| `README.md` | Lab overview, Docker setup, hand-in list | Requires `MODEL.md` (draft ERD + ambiguity log) to be **committed before any schema**. The reviewer checks when it was committed. |
| `BUSINESS_QUESTIONS.md` | The 5 business questions and the no-double-booking rule | Fixes "today" as 2025-02-28 and "last month" as February 2025. Bookings are whole hours. Says the data already contains a double-booked room. |
| `data/bookings.csv` | 46 booking rows, one per booked hour | Repeats member details and notes on every row. `current_plan` is the member's plan **today**, not at booking time. |
| `data/invoices.csv` | 16 invoices (8 members x Jan, Feb 2025) | Identifies the member by email only. No issue date, no line items. |
| `data/plans.csv` | 3 plans: FLEX, RESIDENT, STUDIO | Current prices only. No effective dates, no price history. |
| `data/plan_changes.csv` | 2 plan changes | `changed_by` is the word "Manager", a role, not a person. |
| `.gitignore` | Ignores `.idea/`, `.vscode/`, SQLite files | Fine to keep. Java `target/` will need adding later. |
| `.idea/` | Empty IntelliJ workspace | No modules, no data sources configured. |

**Starter code:** none. There is no `pom.xml`, no Java source, no SQL. This matches the brief.

**Git:** at the time of investigation this folder was **not a Git repository**. See section 8. (Update: initialised locally on branch `main` at the start of Stage 2.)

---

## 2. Entities and attributes visible in the data

| Entity (implied) | Attributes seen | Where |
|---|---|---|
| Member | name, email, company, notes, current plan | bookings, invoices, plan_changes |
| Company | name only | bookings (`company`) |
| Resource | name (Room A, Room B, Desk 1 to 3), type (ROOM, DESK) | bookings |
| Booking | id, member, resource, hour start | bookings |
| Plan | code, monthly fee (GHS), included room hours, extra room hour price | plans |
| Plan change / membership history | member, old plan, new plan, date, changed by | plan_changes |
| Invoice | number, member, billing month, amount (GHS), status (PAID, ISSUED) | invoices |
| Member note | free text | bookings (`member_notes`) |

---

## 3. Data-quality findings

All counts below were produced by a profiling script run over the four CSV files, not estimated by eye.

### 3.1 The double booking (the conflict the brief tells us to find)

| booking_id | member | resource | hour |
|---|---|---|---|
| 44 | Nii Armah (RESIDENT) | Room A | 2025-02-20 11:00 |
| 45 | Zainab Musah (FLEX) | Room A | 2025-02-20 11:00 |

This is the **only** resource/hour clash in the file. No member is booked into two resources at the same hour.

There is no "created at" timestamp, so the data cannot prove which booking was made first. The booking id is the best evidence available: section 3.4 shows ids follow the order rows were **entered**, so booking 44 was entered before booking 45. Whatever we decide, booking 45 must not be silently dropped: it has to be kept in an import-exceptions record so a manager can resolve it.

### 3.2 Inconsistent member records (Linda Owusu)

Booking 46 differs from Linda's other 5 rows:

- email `LINDA@owusuco.com` instead of `linda@owusuco.com`
- company blank instead of `Owusu & Co`
- notes blank instead of `Invoice to the company, attention accounts`

Same name, same email when compared case-insensitively. This is one person entered inconsistently. It is a textbook **update anomaly**: because member details are copied onto every booking, one copy drifted. It also shows emails must be compared case-insensitively in the database.

### 3.3 "Freelance" is not a company

16 booking rows (Kojo Anane and Naa Dedei) have `company = Freelance`. Treating it as a company would make two unrelated freelancers look like colleagues at the same firm. It means "no company".

### 3.4 Booking ids are not in time order

Booking 43 (Tunde Bello, 2025-02-05 10:00) appears after bookings dated 2025-02-27. Rows 43 to 46 look like late additions. So the id does not follow the date of the booked hour. It does look like it follows the order in which rows were entered, which is relevant to resolving the clash in 3.1.

### 3.4a There are no January bookings

Every booking is in February 2025, but invoices exist for January too. January usage is unknown, so January invoices cannot be checked against usage (for example, whether anyone should have paid for extra room hours). The export appears to cover February only.

### 3.5 A member with no bookings and no name (Efua)

`efua@greenghana.org` has two invoices (2,000 GHS each, Jan and Feb) and **no bookings**. Her full name, company and plan are not recorded anywhere.

- Her amount matches the STUDIO fee, which is evidence of her plan, but not proof.
- Her company might be "Green Ghana" from the email domain. That cannot safely be inferred.
- She matters for Question 3: she pays for 30 included room hours and used 0.

### 3.6 Tunde Bello's note conflicts with the data

His note says "Team of four, books Room B weekly", but he has exactly 1 booking in February. Either bookings are missing from the export or the note is out of date. We cannot tell which.

### 3.7 Missing values

| Column | Blanks | Meaning |
|---|---|---|
| `bookings.member_notes` | 14 of 46 | Bright Asare and Zainab Musah have no notes (normal); Linda's row 46 is blank by mistake |
| `bookings.company` | 1 of 46 | Linda's row 46, a data-entry error |
| every other column | 0 | |

### 3.8 Duplicates

- No duplicate booking ids.
- No duplicate invoice per member per month.
- No duplicate invoice numbers.
- Member details are duplicated on every booking row by design of the export (7 members spread over 46 rows).

---

## 4. What the data tells us about history

### 4.1 Plan history we can reconstruct

| Member | Before | After | Changed on | Evidence |
|---|---|---|---|---|
| Bright Asare | RESIDENT | STUDIO | 2025-01-15 | plan_changes |
| Zainab Musah | RESIDENT | FLEX | 2025-02-01 | plan_changes |

Everyone else shows no change, so their current plan is assumed to have applied for all of January and February. We do **not** know when anyone actually joined. The earliest evidence of membership is the January 2025 invoice.

### 4.2 Bookings show today's plan, not the plan at the time

`bookings.current_plan` is overwritten when the plan changes. In this file it happens to be correct for February, because both changes took effect on or before 2025-02-01. For any earlier booking it would be wrong. This is the "previous plan information is lost" problem from the brief.

### 4.3 What the invoices reveal about when they were raised

Every invoice equals exactly one plan's monthly fee. There are no overage charges, no proration, no line items.

The two plan changes let us narrow down when January invoices were raised:

- **Bright** changed to STUDIO on 2025-01-15, and his January invoice is 2,000 (STUDIO). So the invoice was raised **after** 15 January, and the change was not prorated.
- **Zainab** changed to FLEX on 2025-02-01, and her January invoice is 900 (RESIDENT). So the invoice was raised **before** 1 February.

Conclusion: the evidence is consistent with "a monthly invoice is raised at the end of the billing month and charges the plan in force on its last day". That is an inference, not a stated rule, and it goes into the ambiguity log.

### 4.4 Answering Question 4 from today's data

Zainab's January invoice was 900 GHS because she was on RESIDENT (900/month) for all of January. February is 300 GHS because she moved to FLEX (300/month) on 2025-02-01. Today this can only be explained by joining three files by email and assuming the plan prices never changed. The new design must store, on the invoice itself, which plan version and price were billed.

### 4.5 Price history

`plans.csv` has today's prices only. If a plan's fee changed in the past, the old value is gone. Nothing in the data proves a price has changed, but the brief says management wants to know who changed prices and when, so the design must keep price versions.

### 4.6 Audit trail

- Plan changes: recorded with a date, but `changed_by = Manager` is a role. If The Hub has more than one manager, the actor cannot be identified.
- Booking changes and cancellations: not recorded at all.
- Price changes: not recorded at all.

---

## 5. February usage snapshot (raw data, before any fix)

Room hours and desk hours booked in February 2025, against the plan's included room hours:

| Member | Plan today | Room hrs | Desk hrs | Included room hrs |
|---|---|---:|---:|---:|
| Bright Asare | STUDIO | 4 | 2 | 30 |
| Efua (surname unknown) | not recorded (fee suggests STUDIO) | 0 | 0 | 30? |
| Kojo Anane | FLEX | 2 | 3 | 4 |
| Linda Owusu | RESIDENT | 5 | 2 | 10 |
| Naa Dedei | FLEX | 4 | 7 | 4 |
| Nii Armah | RESIDENT | 3 | 6 | 10 |
| Tunde Bello | RESIDENT | 1 | 0 | 10 |
| Zainab Musah | FLEX | 2 (1 if booking 45 is rejected) | 5 | 4 |

Room availability in February 2025: 20 weekdays x 8 hours (09:00 to 17:00) = **160 hours per room**.
Raw room hours booked: Room A 7 (6 once the clash is resolved), Room B 14.

Two observations for later:

- Plans only price **room** hours. Desk hours are booked and recorded but have no price and no allowance. Whether desk hours count towards "hours their plan includes" (Question 3) is an ambiguity.
- Every room that exists in the data was booked at least once. A room nobody booked would never appear in a bookings export, so the true resource list is unknown.

---

## 6. Free-form notes

There are 5 distinct notes, all about the **member**, none about a specific booking:

| Member | Note | What kind of information it really is |
|---|---|---|
| Linda Owusu | Invoice to the company, attention accounts | A **billing rule**. It changes who the invoice is addressed to. |
| Kojo Anane | Brings a dog on Fridays (approved) | An approved special arrangement |
| Naa Dedei | Prefers the window desk | A preference |
| Nii Armah | Needs a quiet room for client calls | A preference / need |
| Tunde Bello | Team of four, books Room B weekly | A usage pattern; possibly a company account |

Implications:

- Notes are short, human-written text. They are read by staff, not queried or aggregated.
- One of them (Linda's) is actually structured business data hiding in a note. Billing-related facts should not live in free text where invoicing cannot rely on them.
- Copying notes onto every booking caused the blank note on booking 46.

This is evidence for the Stage 2 decision on PostgreSQL versus a document store. It does not by itself justify JSONB.

---

## 7. Information that cannot safely be inferred

| Missing fact | Why it matters |
|---|---|
| Which of bookings 44 and 45 is the legitimate one | Resolving the double booking |
| Efua's name, company and plan | Member record, Question 3 |
| Member join dates and plan start dates | Plan-on-a-date (Q5) before January 2025 |
| Whether any rooms or desks exist that were never booked | Question 1 must include rooms nobody booked |
| Whether desk hours count towards plan allowances | Question 3 |
| Invoice issue dates and due dates | Question 4 ("when it was raised") |
| How mid-month plan changes are billed (proration) | Invoice reconstruction |
| Who "Manager" is | Audit requirement |
| Whether plan prices have ever changed | Price history |
| Whether bookings can be cancelled, and whether cancelled hours count | Utilisation and usage |
| January 2025 bookings | Whether January invoices should have included extra room hours |
| Time zone of booking times | Ghana uses GMT all year with no daylight saving, so this is low risk |
| Public holidays | The brief defines availability as weekdays 09:00 to 17:00, so holidays are ignored |

---

## 8. Environment findings (Docker and tools)

Verified with read-only commands. Nothing was created, stopped or changed.

| Check | Result |
|---|---|
| Container `labdb` | Running, image `postgres:17` (PostgreSQL 17.12) |
| Volume `hub_pgdata` | Exists, mounted at `/var/lib/postgresql/data` |
| Database `hub_coworking` | **Already exists** and is **empty** (only the default `public` schema) |
| Container port mapping | **Host 5433 -> container 5432**, not 5432 as described |
| Host port 5432 | Taken by a **locally installed PostgreSQL 18** Windows service (`postgresql-x64-18`) |
| Java | OpenJDK 25.0.5 |
| Maven | 3.10.1 |
| Python | available (used only for profiling) |
| Git repository | **None**: this folder has no `.git` |

**Why the port matters.** If Java connects to `localhost:5432` it will reach the Windows PostgreSQL 18 server, not the Docker container. It will either fail to log in or connect to the wrong database, and the errors will be confusing. The working connection to the container is `localhost:5433`. Inside the container (`docker exec ... psql`) the port is still 5432, which is why `docker exec` works regardless.

Recommendation: use port **5433** in all application configuration and documentation, and make the URL configurable. Do not stop the Windows service or recreate the container; neither is needed.

**Why Git matters now.** The README says the reviewer checks **when** `MODEL.md` was committed relative to the schema. That only works if the repository exists and `MODEL.md` is committed before any DDL file. The folder name suggests a GitHub Classroom repository; if so, it should be cloned (or this folder linked to it) before Stage 3 ends.

---

## 9. Initial modelling implications

1. **Member** becomes its own table with a surrogate key, email unique case-insensitively. Fixes 3.2 and the repeated details.
2. **Company** is optional for a member. "Freelance" becomes no company.
3. **Resource** becomes its own table with a type. The full inventory must be stated, not inferred from bookings.
4. **Booking** stores member, resource and time slot only. The database must reject a second booking of the same resource for an overlapping hour (exclusion constraint or unique constraint, decided in Stage 4).
5. **Plan** must be separated from **plan price versions** with effective dates, so price changes do not rewrite history.
6. **Membership** (member on plan from date X to date Y) replaces the overwritten `current_plan` and the change log. Q5 becomes a date-range lookup.
7. **Invoice** gets **line items** that record the plan version and unit price billed, so a disputed invoice explains itself without joining against today's prices.
8. **Audit** needs a real **staff user** as the actor, not the word "Manager".
9. **Import exceptions** table to hold rejected source rows such as booking 45, with the reason.
10. **Virtual office**: plans and what a plan entitles you to (room hours, desk access, mail handling, business address) are different things. Separating them is the likely route; evaluated in Stage 2.
11. **Notes**: member-level, few, short, unqueried. Leaning towards a simple PostgreSQL notes table plus moving the billing instruction into a proper column. Final reasoning in Stage 2 and the design rationale.
