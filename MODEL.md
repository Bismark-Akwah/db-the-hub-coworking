# The Hub Coworking: Data Model

Status: **DRAFT for the modelling check-in.** All sections are ready for review.
No schema has been written. Per the README and the lab brief, this file is committed and reviewed **before** any DDL.

Contents: 1 Requirements, 2 History and audit, 3 Ambiguity log, 4 Expected answers, 5 Conceptual ERD, 6 Logical ERD, 7 Relationships and cardinalities, 8 Business rules, 9 How the model answers each question.

Supporting evidence: [docs/01-source-data-investigation.md](docs/01-source-data-investigation.md).

How to read this document:

- **Requirement** = something the business stated, or something the business questions cannot be answered without.
- **Assumption** = a decision we made because the business did not say. Every assumption is in the ambiguity log (section 3) with its evidence, so it can be challenged.
- Business "today" is **2025-02-28**. Money is in **Ghana cedis (GHS)**.

---

## 1. Requirements

### 1.1 Explicit requirements (stated in the brief or BUSINESS_QUESTIONS.md)

| ID | Requirement | Source |
|---|---|---|
| R01 | Members hold memberships on a plan. | Brief |
| R02 | Members book meeting rooms and desks by the whole hour. | Brief, Questions |
| R03 | Bookings are invoiced. | Brief |
| R04 | **A room or desk can never be booked twice for the same hour. The database must refuse the second booking.** | Questions |
| R05 | Room utilisation: hours booked in a month as a share of available hours (weekdays 09:00 to 17:00), for every room, including rooms nobody booked. | Q1 |
| R06 | Revenue per member: invoiced amounts per member per month. | Q2 |
| R07 | Under-use: members who booked fewer hours in a month than their plan includes. | Q3 |
| R08 | Reconstruct **any booking and any invoice** for a dispute: for an invoice, the plan in force when it was raised and why its amount differs from another month; for a booking, what it was and how it changed. | Brief, Q4 |
| R09 | The plan a member was on, on any given date. | Q5 |
| R10 | Changing a member's plan must not lose the previous plan. | Brief |
| R11 | Management can see **who** changed bookings or prices, and **when**. | Brief |
| R12 | Staff can keep free-form notes about members and their companies. The manager is unsure whether they belong in the main database, so a reasoned recommendation is required. | Brief |
| R13 | The model must accommodate virtual-office memberships (business address, mail handling, no desk) without a rebuild. | Brief |

### 1.2 Implied requirements (needed to meet the explicit ones, or shown by the data)

| ID | Requirement | Why it is implied |
|---|---|---|
| R14 | A member is identified by a key that does not change. Email is unique, compared case-insensitively. | Invoices and plan changes currently link by email. `LINDA@` vs `linda@` shows email is fragile (Stage 1, 3.2). |
| R15 | Plan prices and allowances are kept as **dated versions**, never overwritten. | R08 and R11: you cannot explain an old invoice, or show a price change, if the old price is gone. |
| R16 | An invoice records **what it charged**: which plan version, quantity, unit price, line amount. | R08: the invoice must explain itself without being recomputed from today's prices. |
| R17 | A member has at most one plan at any moment; membership periods never overlap. | R09 needs exactly one answer per date. |
| R18 | Every audited change records an identifiable **staff member**, not a role. | R11. The current log says only "Manager". |
| R19 | A cancelled booking stays on record but no longer blocks the slot or counts as usage. | R04, R05, R07 and R11 together: deleting bookings destroys the evidence, keeping them active blocks the room. |
| R20 | Source rows that break the new rules are kept and reported, not silently discarded. | Lab instruction. The source contains one double booking and one inconsistent member row. |

---

## 2. History and audit requirements

The brief mixes three different needs. They are kept apart because each answers a different question.

| Kind of record | Question it answers | Who uses it | Example in this model |
|---|---|---|---|
| **Current record** | What is true now? | Daily operations | A confirmed booking; a member's contact details |
| **Historical version** (effective-dated business data) | What was true on date X? | Reports and the five business questions | Member was on RESIDENT from 2025-01-01 until 2025-01-15; FLEX cost 300 GHS from 2025-01-01 |
| **Snapshot** (frozen copy at a business event) | What exactly did we charge? | Invoice disputes | Invoice line: "RESIDENT monthly fee, 1 x 900 GHS" |
| **Audit event** | Who changed what, when, and from what to what? | Management, dispute investigation | "Staff member Ama changed booking 12 from Desk 3 to Desk 1 at 2025-02-09 14:02" |

Historical versions are **business data**: queries read them every day. Audit events are **accountability data**: normally only read when investigating. Mixing them (for example, answering Q5 from an audit log) makes ordinary queries depend on the audit mechanism, so we don't.

| Business need | Requirement | How it will be supported |
|---|---|---|
| Plan on a date (Q5) | R09, R10, R17 | Effective-dated membership periods, no overlaps enforced by the database |
| Explain an old invoice (Q4) | R08, R16 | Invoice lines reference the plan price version and copy the unit price at the time |
| Price changes are visible | R11, R15 | New price version per change; old versions are never updated in place |
| Who changed bookings and prices | R11, R18 | Audit events written by database triggers, with the acting staff member required |
| Disputed bookings | R11, R19 | Bookings are cancelled, not deleted; every change is audited |
| Data imported from spreadsheets | R20 | Import-issue records that keep the original row and the reason |

---

## 3. Ambiguity log

Columns: **What is unclear**, **Evidence**, **Working assumption**, **Reason**, **Impact on the model**.

### A. Conflicts and gaps in the source data

| ID | What is unclear | Evidence | Working assumption | Reason | Impact on the model |
|---|---|---|---|---|---|
| AMB-01 | Which of the two clashing bookings is valid | Bookings 44 (Nii Armah) and 45 (Zainab Musah): Room A, 2025-02-20 11:00 | **Keep 44, reject 45.** Record 45 as an import issue for the manager to resolve with the member. | Ids follow the order rows were entered (Stage 1, 3.4), so 44 was entered first. The new constraint would have accepted 44 and refused 45 at that moment. The import replays that outcome. | Booking 45 is not loaded as a booking. Zainab's February room hours are 1, not 2. Import-issue table needed. |
| AMB-02 | Is booking 46 a different Linda Owusu? | `LINDA@owusuco.com`, blank company, blank notes; same name | Same member. Blank company and notes are missing copies, not changes. | Emails are case-insensitive in practice. A change of company would not also wipe the notes. | Email unique **case-insensitively**. Inconsistency logged as an import issue. |
| AMB-03 | What "Freelance" means as a company | 16 rows, two unrelated members | It means **no company**. | Treating it as a company makes unrelated people look like colleagues. | Company is optional for a member. |
| AMB-04 | Efua's name, company and plan | Only `efua@greenghana.org` and two 2,000 GHS invoices exist | Name recorded as **"Efua"** (taken from the email address, surname unknown). Company **unknown** (left empty). Plan **STUDIO** from 2025-01-01. All three flagged as import issues to confirm. | STUDIO is the only plan costing 2,000 GHS, and both invoices match it. The given name comes from her own address. The company cannot be read from a web domain with any confidence. | She is a member with **no bookings**: a needed test case for Q3 (0 of 30 hours). |
| AMB-05 | Tunde's note says he books weekly; data shows 1 booking | Booking 43 only | Trust the booking records. Keep the note unchanged. | Notes are informal; bookings are the system of record. | None to structure. Logged as an observation. |
| AMB-06 | January bookings are missing | All 46 bookings are in February; invoices cover January too | The export covers February only. January usage is unknown. | No evidence either way. | Usage questions are answered for February only. No January overage can be checked. |
| AMB-07 | Do rooms or desks exist that were never booked? | A bookings export can only show resources that were booked | The inventory is the **5 resources seen**: Room A, Room B, Desk 1, Desk 2, Desk 3. | We must not invent rooms in the real seed data. | Resources are their own table, independent of bookings. The "room nobody booked" case is shown in a **separate test script** that adds a room inside a transaction and rolls it back, so the real data stays honest. |

### B. Memberships and plan history

| ID | What is unclear | Evidence | Working assumption | Reason | Impact on the model |
|---|---|---|---|---|---|
| AMB-08 | When memberships started | No join dates anywhere; earliest evidence is January invoices | Each member's first known plan starts **2025-01-01** ("earliest known", not "joined on"). | It is the earliest date the data supports. Earlier dates would be invented. | Q5 for a date before 2025-01-01 returns **no plan** rather than a guess. |
| AMB-09 | What a plan change date means | `changed_on` 2025-01-15 and 2025-02-01 | The new plan applies **from the start of** `changed_on`; the old plan applies **up to but not including** that day. | It matches Zainab: FLEX from 1 February gives a FLEX February invoice. | Periods stored as half-open date ranges `[from, to)`. Bright is RESIDENT on 2025-01-10 and on 2025-01-14, STUDIO on 2025-01-15. |
| AMB-10 | Does a membership belong to the person or to the company? | Invoices and plan changes are keyed by member email | **The person** holds the membership. | All evidence is per person. | Membership references member. Company is descriptive and used for billing address (AMB-17). |
| AMB-11 | Have plan prices ever changed? | `plans.csv` shows one price per plan, no dates | Current prices have applied since **2025-01-01**. Future changes create a new version. | Earliest date we can support; all invoices match these prices. | Plan prices are versioned with an effective-from date. Price versions are never updated in place. |
| AMB-12 | Does a price change affect existing members immediately? | No evidence | **Yes**: a member is billed the plan price version in force on the billing date. | Simplest rule consistent with the data. "Grandfathered" prices could be added later by linking a membership to a price version. | Billing looks up the price version by date. |

### C. Invoicing

| ID | What is unclear | Evidence | Working assumption | Reason | Impact on the model |
|---|---|---|---|---|---|
| AMB-13 | When an invoice is raised, and which plan it charges | No issue date. Bright changed on 15 Jan and was billed STUDIO for January. Zainab changed on 1 Feb and was billed RESIDENT for January. | A monthly invoice is **issued on the last day of the billing month** and charges the **plan in force on that day**, with **no proration**. | It is the only simple rule consistent with both changes (Stage 1, 4.3). | Invoices have a billing month and an issue date. The plan charged is **stored on the invoice line**, so Q4 reads it rather than recomputing it. |
| AMB-14 | How extra room hours are billed | `extra_room_hour_ghs` exists, but no invoice has an extra charge. Nobody exceeded their allowance in February (Naa used exactly 4 of 4). | Extra room hours are charged on a **separate invoice line** at the price version's extra-hour rate. | Keeps "plan fee" and "usage charge" separately explainable in a dispute. | Invoice has one or more lines; each line has a type (plan fee, extra room hours), quantity, unit price and amount. |
| AMB-15 | What "revenue" means in Q2 | Statuses PAID and ISSUED | Revenue = **invoiced** amounts, whether paid or not. Voided invoices are excluded. | The question says "invoiced amounts". | Invoice status includes VOID for corrections. |
| AMB-16 | Can an issued invoice be edited? | No evidence | **No.** Corrections are made by voiding and issuing a new invoice. | Editing an issued invoice destroys exactly the history disputes need. | Enforced in the schema (Stage 4). Status changes are audited. |
| AMB-17 | Linda's note "Invoice to the company, attention accounts" | A billing rule stored as a free-text note | Kept as a **structured billing choice** on the member (invoice addressed to the company), and the note is kept too. | Invoicing must not depend on someone reading a note. | Company entity holds billing details. Member has an "invoice to company" indicator. |

### D. Bookings and usage

| ID | What is unclear | Evidence | Working assumption | Reason | Impact on the model |
|---|---|---|---|---|---|
| AMB-18 | Can one booking cover several hours? | Export is "one row per booked hour"; booked "by the hour" | A booking is **one or more consecutive whole hours** on one resource. Each source row imports as a 1-hour booking. | Real meetings often run 2 to 3 hours. Forcing one row per hour would split one business event into several records. | Booking stores a start and an end, both on the hour. Overlap must be prevented for ranges, not just equal start times. |
| AMB-19 | Can bookings fall outside 09:00 to 17:00 or on weekends? | Q1 defines availability as weekdays 09:00 to 17:00. All 46 source rows comply. | **No**: bookings must fall within weekday opening hours. | Otherwise utilisation could exceed 100% and the Q1 denominator would be wrong. | Enforced by a check constraint. If opening hours change, the constraint changes. |
| AMB-20 | Can bookings be cancelled? | No cancellations in the data | Yes. A cancelled booking is kept, frees the slot, and does not count as usage. | R11 and R19. | Booking has a status. The no-double-booking rule applies only to active bookings. |
| AMB-21 | Do desk hours count toward a plan's included hours (Q3)? | Column is `included_room_hours`; overage is per **room** hour; desks have no price | **Only room hours count.** Desk hours are recorded for usage but are neither limited nor charged. | The plan data only defines a room allowance. | Q3 compares February **room** hours with the included room hours. Naa Dedei (4 of 4) is **not** under-using. |
| AMB-22 | Which plan applies in Q3 if a member changes plan mid-month | No mid-February changes in the data | Use the **plan billed for that month** (in force on the last day; see AMB-13). | Keeps Q3 consistent with what the member actually paid. | Q3 uses the same date logic as invoicing. |
| AMB-23 | Must a member have an active membership to book? | No evidence of bookings outside membership | Yes, as a business rule. **Not** enforced by a constraint in this version. | A cross-table, date-dependent rule needs a trigger. The cost is not justified for this lab, and the gap is recorded. | Documented limitation. A candidate for later work. |
| AMB-24 | Time zone of booking times | No zone in the data | Local time in Accra (GMT, no daylight saving). | Single site; Ghana does not change clocks. | Booking times stored as local wall-clock time. Audit times stored with time zone. |
| AMB-25 | Public holidays in Q1 | Q1 says "weekdays 09:00 to 17:00" | Ignored. February 2025 has 20 weekdays, so **160 available hours per room**. | Follow the question's definition exactly. | Available hours are calculated from a generated calendar of weekdays. |

### E. Audit, notes and future services

| ID | What is unclear | Evidence | Working assumption | Reason | Impact on the model |
|---|---|---|---|---|---|
| AMB-26 | Who "Manager" is | `changed_by = Manager` | Imported changes are attributed to a single staff account, **"Manager (legacy import)"**, marked as legacy. All new changes require a real staff account. | The individual cannot be identified from the data, and we must not invent one. | Staff table. Audit records reference staff. |
| AMB-27 | Which changes must be audited | Brief: "who changed bookings or prices" | Audit **bookings**, **plan prices** and **memberships**. Invoice status changes too (AMB-16). | Bookings and prices are named. Membership changes drive billing disputes. | Audit trigger on those tables. |
| AMB-28 | What the notes are and how they are used | 5 short member-level notes; brief says notes vary and cover preferences and special arrangements | Notes are short text written and read by staff, attached to a **member or a company**, with author and date. Not queried by content. | Matches the data. Facts the business relies on (billing) are moved to proper columns (AMB-17). | Store or not store in PostgreSQL is decided and argued in the design rationale. Working position: a notes table in PostgreSQL. |
| AMB-29 | What a virtual-office membership includes | Brief: business address and mail handling, no desk | A virtual-office plan includes a business address and mail handling, **0** included room hours and **no desk access**. Members may still book a meeting room and pay the extra-hour rate. Price unknown. | Matches the brief. Room access for virtual-office members is common in the industry, but it is an assumption. | Plans and what they include must be modelled so a new service is **added as data, not a new table**. Detailed in Stage 3. |
| AMB-30 | Is mail itself tracked (letters received, forwarded)? | Not mentioned | **Out of scope** for now. | No requirement or data. | The model must not block adding it later. |

---

## 4. Expected answers under these assumptions

Worked out by hand from the CSV files **before** any SQL is written. In Stage 6 the SQL results are checked against these. If they differ, either the SQL or an assumption is wrong, and we find out which.

**Q1. Room utilisation, February 2025** (160 available hours per room)

| Room | Hours booked | Utilisation |
|---|---:|---:|
| Room A | 6 (booking 45 rejected) | 3.75% |
| Room B | 14 | 8.75% |

**Q2. Revenue per member (GHS)**

| Member | January | February |
|---|---:|---:|
| Bright Asare | 2,000 | 2,000 |
| Efua | 2,000 | 2,000 |
| Kojo Anane | 300 | 300 |
| Linda Owusu | 900 | 900 |
| Naa Dedei | 300 | 300 |
| Nii Armah | 900 | 900 |
| Tunde Bello | 900 | 900 |
| Zainab Musah | 900 | 300 |
| **Total** | **8,200** | **7,600** |

**Q3. February room hours below plan allowance** (strictly fewer)

| Member | Plan | Room hours used | Included | Under-using? |
|---|---|---:|---:|---|
| Efua | STUDIO | 0 | 30 | Yes |
| Bright Asare | STUDIO | 4 | 30 | Yes |
| Tunde Bello | RESIDENT | 1 | 10 | Yes |
| Nii Armah | RESIDENT | 3 | 10 | Yes |
| Linda Owusu | RESIDENT | 5 | 10 | Yes |
| Zainab Musah | FLEX | 1 | 4 | Yes |
| Kojo Anane | FLEX | 2 | 4 | Yes |
| Naa Dedei | FLEX | 4 | 4 | No |

**Q4. Zainab Musah's January invoice**: INV-003, 900 GHS, plan RESIDENT (900 GHS/month). February's INV-004 is 300 GHS because she moved to FLEX (300 GHS/month) from 2025-02-01. The change was recorded by "Manager (legacy import)".

**Q5. Bright Asare on 2025-01-10**: RESIDENT (STUDIO only from 2025-01-15).

---

## 5. Conceptual ERD

The conceptual model shows **what the business talks about** and how those things relate. No attributes, no keys, no technology. A manager should be able to read it.

```mermaid
erDiagram
    COMPANY |o--o{ MEMBER : "employs"
    MEMBER ||--o{ MEMBERSHIP : "holds over time"
    PLAN ||--o{ MEMBERSHIP : "is held through"
    PLAN ||--|{ PLAN_VERSION : "is priced by"
    PLAN_VERSION }o--o{ SERVICE : "entitles to"
    MEMBER ||--o{ BOOKING : "makes"
    RESOURCE ||--o{ BOOKING : "is reserved by"
    MEMBER ||--o{ INVOICE : "is billed by"
    INVOICE ||--|{ INVOICE_LINE : "itemises"
    PLAN_VERSION |o--o{ INVOICE_LINE : "is charged on"
    MEMBER |o--o{ NOTE : "is described by"
    COMPANY |o--o{ NOTE : "is described by"
    STAFF ||--o{ NOTE : "writes"
    STAFF ||--o{ AUDIT_EVENT : "is accountable for"
```

| Entity | What it represents in the business | Why it must exist |
|---|---|---|
| Member | A person who uses The Hub | Everything is per member: bookings, invoices, plans |
| Company | The organisation a member works for, if any | Billing to a company (Linda), notes about companies (brief), several members from one company (Tunde's team) |
| Plan | A product The Hub sells: FLEX, RESIDENT, STUDIO, later VIRTUAL_OFFICE | Members choose plans; plans group price versions |
| Plan version | The terms of a plan from a given date: fee, included room hours, extra-hour rate | Prices change; old invoices must still be explainable (R15) |
| Service | Something a plan can include: desk access, meeting-room access, business address, mail handling | Lets virtual office be added as data, not as new tables (R13) |
| Membership | A member being on a plan for a period of time | Plan history; "which plan on date X" (R09, R10) |
| Resource | A bookable room or desk | Bookings, utilisation, and rooms nobody booked (Q1) |
| Booking | A member reserving a resource for whole hours | Usage, utilisation, the double-booking rule (R04) |
| Invoice | A monthly bill to a member | Revenue (Q2), disputes (Q4) |
| Invoice line | One charge on an invoice: the plan fee, or extra room hours | Freezes **what** was charged and at **what price** (R16) |
| Note | Free text staff write about a member or company | R12 |
| Staff | A person who works at The Hub and changes data | The "who" in the audit trail; author of notes (R18) |
| Audit event | A record that a staff member changed a booking, price, membership or invoice | Who changed what and when (R11) |

The conceptual model has one **many-to-many** relationship: a plan version can include many services, and a service can be part of many plan versions. Relational tables cannot store many-to-many directly, so the logical model resolves it with an associative entity, **PLAN_ENTITLEMENT**.

---

## 6. Logical ERD

The logical model adds attributes, primary keys (PK), foreign keys (FK), unique keys (UK) and the associative entity. It is still independent of PostgreSQL: types are generic, and specific PostgreSQL types (date ranges, `citext`, exclusion constraints) are chosen in Stage 4.

```mermaid
erDiagram
    COMPANY |o--o{ MEMBER : "employs"
    COMPANY |o--o{ INVOICE : "is billed on"
    MEMBER ||--o{ MEMBERSHIP : "holds"
    PLAN ||--o{ MEMBERSHIP : "is held through"
    PLAN ||--|{ PLAN_VERSION : "is priced by"
    PLAN_VERSION ||--o{ PLAN_ENTITLEMENT : "includes"
    SERVICE ||--o{ PLAN_ENTITLEMENT : "is included in"
    MEMBER ||--o{ BOOKING : "makes"
    RESOURCE ||--o{ BOOKING : "is reserved by"
    MEMBER ||--o{ INVOICE : "is billed by"
    INVOICE ||--|{ INVOICE_LINE : "itemises"
    PLAN_VERSION |o--o{ INVOICE_LINE : "is charged on"
    MEMBER |o--o{ NOTE : "is described by"
    COMPANY |o--o{ NOTE : "is described by"
    STAFF ||--o{ NOTE : "writes"
    STAFF ||--o{ AUDIT_EVENT : "is accountable for"

    STAFF {
        int staff_id PK
        string full_name
        string email UK
        boolean is_active
        boolean is_legacy_account "true only for the imported Manager account"
    }
    COMPANY {
        int company_id PK
        string name UK
        string billing_attention "for example Accounts"
    }
    MEMBER {
        int member_id PK
        int company_id FK "optional"
        string full_name
        string email UK "unique ignoring case"
        boolean invoice_to_company "requires a company"
        timestamp created_at
    }
    PLAN {
        int plan_id PK
        string code UK "FLEX, RESIDENT, STUDIO"
        string name
    }
    PLAN_VERSION {
        int plan_version_id PK
        int plan_id FK "UK with effective_from"
        date effective_from "applies until the next version starts"
        decimal monthly_fee
        int included_room_hours
        decimal extra_room_hour_fee
    }
    SERVICE {
        string service_code PK "DESK_ACCESS, MEETING_ROOM_ACCESS, BUSINESS_ADDRESS, MAIL_HANDLING"
        string description
    }
    PLAN_ENTITLEMENT {
        int plan_version_id PK, FK
        string service_code PK, FK
    }
    MEMBERSHIP {
        int membership_id PK
        int member_id FK
        int plan_id FK
        date valid_from "inclusive"
        date valid_to "exclusive, empty means current"
    }
    RESOURCE {
        int resource_id PK
        string name UK
        string resource_type "ROOM or DESK"
    }
    BOOKING {
        int booking_id PK
        int member_id FK
        int resource_id FK
        timestamp starts_at "on the hour"
        timestamp ends_at "on the hour, after starts_at"
        string status "CONFIRMED or CANCELLED"
        timestamp created_at
        timestamp cancelled_at "only when cancelled"
        int legacy_booking_id UK "row id in bookings.csv"
    }
    INVOICE {
        int invoice_id PK
        string invoice_no UK
        int member_id FK
        int billed_to_company_id FK "company invoiced, if any, frozen at issue"
        date billing_month "first day of the month"
        date issued_on
        string status "DRAFT, ISSUED, PAID, VOID"
    }
    INVOICE_LINE {
        int invoice_line_id PK
        int invoice_id FK "UK with line_no"
        int line_no
        string line_type "PLAN_FEE or EXTRA_ROOM_HOURS"
        int plan_version_id FK
        string description
        int quantity
        decimal unit_price "price agreed at the time"
    }
    NOTE {
        int note_id PK
        int member_id FK "exactly one of member or company"
        int company_id FK "exactly one of member or company"
        int author_staff_id FK
        string body
        timestamp created_at
    }
    AUDIT_EVENT {
        int audit_event_id PK
        string table_name
        string record_key
        string action "INSERT, UPDATE, DELETE"
        int staff_id FK "required"
        timestamp changed_at
        string old_values "row before the change"
        string new_values "row after the change"
    }
    IMPORT_ISSUE {
        int import_issue_id PK
        string source_file
        string source_record_ref
        string issue_type
        string detail
        string original_row "copied exactly as found"
        string resolution_status "OPEN or RESOLVED"
    }
```

`IMPORT_ISSUE` has no relationships on purpose. It records source rows that were **not** loaded or were loaded with a correction, so it cannot depend on the rows it is reporting about.

### 6.1 Key modelling decisions (and what each fixes)

| Decision | Problem it fixes | Requirement |
|---|---|---|
| **Membership** is separate from member, with a date range | `current_plan` was overwritten, so history was lost | R09, R10, R17 |
| **Plan** is separate from **plan version** | A price change would rewrite every old invoice's meaning | R15, R11 |
| A plan version has only `effective_from`; its end is the next version's start | Version end dates could otherwise overlap or leave gaps | R15 |
| A membership has `valid_from` **and** `valid_to` | Unlike price versions, a member can genuinely have a gap (they leave and rejoin), so the end must be explicit | R17 |
| **Service** and **plan entitlement** are separate from plan | Virtual office needs "address and mail, no desk"; a new service becomes a new row, not a new column | R13 |
| A booking is a **time range** (`starts_at`, `ends_at`), not one row per hour | A 3-hour meeting is one business event, and the rule must stop overlaps, not just equal start times | R02, R04 |
| Bookings are **cancelled, never deleted** | Disputed bookings can be reconstructed | R08, R19 |
| **Invoice lines** store the plan version and the unit price | The invoice explains itself; Q4 reads facts, not guesses | R08, R16 |
| `billed_to_company_id` is stored on the invoice | If Linda changes company later, her old invoices still show who was billed | R08 |
| **Audit event** is separate from business tables and requires a staff member | Who changed what and when, without cluttering everyday queries | R11, R18 |
| `legacy_booking_id` on booking | Any imported booking can be traced back to its row in `bookings.csv` | R20 |

### 6.2 What is deliberately **not** stored

Each of these can be **calculated** from stored facts. Storing it as well would create two copies that can disagree, which is exactly the problem in the spreadsheets.

| Not stored | Derived from |
|---|---|
| A member's current plan | The membership whose period contains today |
| A member's status (active / left) | Whether they have a current membership |
| Invoice total | Sum of its lines (quantity x unit price) |
| Invoice line amount | quantity x unit price (a computed column at most, never typed in) |
| Plan version end date | The next version's `effective_from` |
| Hours booked | `ends_at - starts_at` |

One deliberate exception: `INVOICE_LINE.unit_price` repeats the plan version's fee. This is a **snapshot**, not an accident. An invoice is a legal record of what was agreed at the time, and it must stay correct even if a discount is applied or a plan version is later found to be wrong. The rationale document will argue why this does not break 3NF in a meaningful way.

---

## 7. Relationships and cardinalities

Read "1 to 0..*" as "one of the left can have zero or more of the right". The referential action is the planned behaviour when someone tries to delete the parent row; it is confirmed in Stage 4.

| Relationship | Cardinality | Optional? | Business reason | Planned action on parent delete |
|---|---|---|---|---|
| Company employs Member | 0..1 to 0..* | A member may have no company (freelancers) | AMB-03 | **Restrict**: you cannot delete a company members still belong to |
| Member holds Membership | 1 to 0..* | A member may have no membership yet, or have left | History of plans | **Restrict**: plan history must survive |
| Plan is held through Membership | 1 to 0..* | A new plan may have no members yet | | **Restrict** |
| Plan is priced by Plan version | 1 to 1..* | Every plan has at least one version | R15 | **Restrict**: versions are history |
| Plan version includes Service (via Plan entitlement) | many to many | A plan version may include no services | R13 | **Cascade** from plan version: entitlements are part of the version's definition and mean nothing without it. **Restrict** from service |
| Member makes Booking | 1 to 0..* | Members can have no bookings (Efua) | Q3 must include them | **Restrict**: bookings are evidence in disputes |
| Resource is reserved by Booking | 1 to 0..* | Resources can have no bookings | Q1 must include them | **Restrict**: you retire a room, you do not erase its history |
| Member is billed by Invoice | 1 to 0..* | A brand-new member may have no invoice yet | | **Restrict**: invoices are financial records |
| Company is billed on Invoice | 0..1 to 0..* | Most invoices go to the person | AMB-17 | **Restrict** |
| Invoice itemises Invoice line | 1 to 1..* | An issued invoice has at least one line | R16 | **Cascade**: lines are part of the invoice. Only draft invoices can ever be deleted (AMB-16) |
| Plan version is charged on Invoice line | 0..1 to 0..* | Plan fee and extra-hour lines always reference a version; a future manual adjustment line might not | R08 | **Restrict**: a version that has been billed can never disappear |
| Member / Company is described by Note | 0..1 to 0..* each; a note belongs to **exactly one** of them | | R12 | **Cascade**: notes belong to their subject. In practice this only happens for a member created by mistake, because a member with bookings or invoices cannot be deleted at all |
| Staff writes Note | 1 to 0..* | | Author is known | **Restrict** |
| Staff is accountable for Audit event | 1 to 0..* | | R18 | **Restrict**: staff leave by being made inactive, never deleted, so the audit trail keeps its actor |

---

## 8. Business rules the database will enforce

These become constraints and triggers in Stage 4. Each one is a rule that the source data shows going wrong, or that the brief says must never happen.

| ID | Rule | Planned mechanism |
|---|---|---|
| BR01 | Two **confirmed** bookings for the same resource never overlap in time | Exclusion constraint on resource + time range, ignoring cancelled bookings |
| BR02 | Bookings are whole hours, on one day, within weekdays 09:00 to 17:00 | Check constraints |
| BR03 | A member's membership periods never overlap | Exclusion constraint on member + date range |
| BR04 | Member email is unique, ignoring case | Unique constraint on a case-insensitive email |
| BR05 | A plan has at most one version starting on a given date | Unique (plan, effective_from) |
| BR06 | At most one non-void invoice per member per billing month | Partial unique constraint |
| BR07 | Money is never negative; quantities are positive; billing month is the first of a month | Check constraints |
| BR08 | "Invoice to company" requires the member to have a company | Check constraint |
| BR09 | A note belongs to exactly one member or one company | Check constraint |
| BR10 | Issued, paid and void invoices and their lines cannot be edited, except to change status | Trigger |
| BR11 | Every change to bookings, plan versions, memberships and invoices is audited with a known staff member, or refused | Trigger that reads the acting staff member set by the application |
| BR12 | A cancelled booking has a cancellation time; a confirmed one does not | Check constraint |

Known gap (AMB-23): "a member must have an active membership to book" is **not** enforced in this version.

---

## 9. How the model answers each business question

| Question | Path through the model |
|---|---|
| Q1 Room utilisation | All `RESOURCE` rows of type ROOM, **left** joined to confirmed `BOOKING` rows in February, divided by weekday opening hours generated for February. The left join keeps rooms nobody booked. |
| Q2 Revenue per member | All `MEMBER` rows, **left** joined to non-void `INVOICE` rows and their `INVOICE_LINE` amounts for January and February. |
| Q3 Under-use | Each member's `MEMBERSHIP` in force on 2025-02-28, its `PLAN_VERSION` in force that day for `included_room_hours`, compared with confirmed ROOM bookings in February, **left** joined so a member with no bookings counts 0. |
| Q4 Invoice reconstruction | `INVOICE` to `INVOICE_LINE` to `PLAN_VERSION` to `PLAN` for both months; `MEMBERSHIP` history and `AUDIT_EVENT` show when the plan changed and who changed it. |
| Q5 Plan on a date | The `MEMBERSHIP` row whose period contains the date, joined to `PLAN`. |
| Virtual office (future) | New `PLAN` VIRTUAL_OFFICE, a `PLAN_VERSION` with 0 included room hours, and `PLAN_ENTITLEMENT` rows for BUSINESS_ADDRESS and MAIL_HANDLING only. No new tables. |
