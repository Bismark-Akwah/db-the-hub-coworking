# Logical ERD

This is the logical ERD for [MODEL.md section 6](../MODEL.md#6-logical-erd). It was first committed there as a single diagram, before the schema, in `3374401`. It has been moved here and redrawn for clarity. Nothing is added, removed or renamed; only the drawing changed:

- a **key** to the symbols;
- an **overview** with entity names only, so the relationships are easy to follow;
- **four small diagrams**, one per subject area, with the attributes;
- the rules that were written inside the boxes moved into short lists under each diagram.

GitHub draws these diagrams automatically. In IntelliJ, turn on Mermaid in the Markdown preview (Settings → Languages & Frameworks → Markdown → Markdown Extensions → Mermaid).

---

## How to read the diagrams

**The line between two entities** says how many of each can be linked. Read each end from the entity **across the line**.

| Symbol at the end of a line | Meaning |
|---|---|
| `\|\|` | exactly one |
| `o\|` or `\|o` | zero or one (optional) |
| `\|{` or `}\|` | one or more |
| `o{` or `}o` | zero or more |

**Example:** `MEMBER ||--o{ BOOKING : makes` reads "a member makes **zero or more** bookings; each booking is made by **exactly one** member".

**Markers on attributes:** **PK** is the primary key, **FK** a foreign key (a link to another entity), and **UK** a unique key (no two rows may share the value).

**Types are generic** (int, string, decimal, date, timestamp, boolean) because this is the logical model. The PostgreSQL types are in [docs/02](02-physical-design.md).

---

## 1. Overview: every entity and relationship

```mermaid
erDiagram
    COMPANY |o--o{ MEMBER : "employs"
    MEMBER ||--o{ MEMBERSHIP : "holds"
    PLAN ||--o{ MEMBERSHIP : "is held through"
    PLAN ||--|{ PLAN_VERSION : "is priced by"
    PLAN_VERSION ||--o{ PLAN_ENTITLEMENT : "includes"
    SERVICE ||--o{ PLAN_ENTITLEMENT : "is included in"
    MEMBER ||--o{ BOOKING : "makes"
    RESOURCE ||--o{ BOOKING : "is reserved by"
    MEMBER ||--o{ INVOICE : "is billed by"
    COMPANY |o--o{ INVOICE : "is billed on"
    INVOICE ||--|{ INVOICE_LINE : "itemises"
    PLAN_VERSION |o--o{ INVOICE_LINE : "is charged on"
    MEMBER |o--o{ NOTE : "is described by"
    COMPANY |o--o{ NOTE : "is described by"
    STAFF ||--o{ NOTE : "writes"
    STAFF ||--o{ AUDIT_EVENT : "is accountable for"
```

**IMPORT_ISSUE** is not shown here because it has **no relationships, on purpose**. It records source rows that were not loaded, or were loaded with a correction, so it cannot point at the rows it reports on. It appears in diagram 5.

The model has four subject areas, and each is drawn next:

| Subject area | Entities | Answers |
|---|---|---|
| 2. Members and plans | COMPANY, MEMBER, MEMBERSHIP, PLAN, PLAN_VERSION, SERVICE, PLAN_ENTITLEMENT | Q3, Q5, the virtual office |
| 3. Bookings | MEMBER, RESOURCE, BOOKING | Q1, Q3, no double booking |
| 4. Billing | MEMBER, COMPANY, INVOICE, INVOICE_LINE, PLAN_VERSION | Q2, Q4 |
| 5. People, notes and audit | STAFF, NOTE, AUDIT_EVENT, IMPORT_ISSUE | who changed what; notes; migration issues |

In diagrams 3 to 5, an entity that belongs to another area is shown with **its key only**. Its full attributes are in its own diagram.

---

## 2. Members and plans

```mermaid
erDiagram
    COMPANY |o--o{ MEMBER : "employs"
    MEMBER ||--o{ MEMBERSHIP : "holds"
    PLAN ||--o{ MEMBERSHIP : "is held through"
    PLAN ||--|{ PLAN_VERSION : "is priced by"
    PLAN_VERSION ||--o{ PLAN_ENTITLEMENT : "includes"
    SERVICE ||--o{ PLAN_ENTITLEMENT : "is included in"

    COMPANY {
        int company_id PK
        string name UK
        string billing_attention
    }
    MEMBER {
        int member_id PK
        int company_id FK
        string full_name
        string email UK
        boolean invoice_to_company
        timestamp created_at
    }
    MEMBERSHIP {
        int membership_id PK
        int member_id FK
        int plan_id FK
        date valid_from
        date valid_to
    }
    PLAN {
        int plan_id PK
        string code UK
        string name
    }
    PLAN_VERSION {
        int plan_version_id PK
        int plan_id FK
        date effective_from
        decimal monthly_fee
        int included_room_hours
        decimal extra_room_hour_fee
    }
    SERVICE {
        string service_code PK
        string description
    }
    PLAN_ENTITLEMENT {
        int plan_version_id PK, FK
        string service_code PK, FK
    }
```

**Rules not visible in the diagram**

- **MEMBERSHIP** is a member's plan for a period. `valid_from` is included; `valid_to` is **excluded**, and empty means "current". A member's periods never overlap, so each date has at most one plan (Q5). A plan change ends one membership and starts the next.
- **PLAN_VERSION** is a plan's terms from a date. A version applies until the next version of the same plan starts. `(plan_id, effective_from)` is unique. A price change adds a version and never edits an old one.
- **PLAN_ENTITLEMENT** lists what a plan version includes (DESK_ACCESS, MEETING_ROOM_ACCESS, BUSINESS_ADDRESS, MAIL_HANDLING). The virtual office is a plan whose version includes only BUSINESS_ADDRESS and MAIL_HANDLING, with 0 room hours.
- **MEMBER:** `email` is unique ignoring case. `company_id` is optional (freelancers). `invoice_to_company` is only allowed when the member has a company.
- **COMPANY:** `billing_attention` is who invoices are addressed to, for example "Accounts".

---

## 3. Bookings

```mermaid
erDiagram
    MEMBER ||--o{ BOOKING : "makes"
    RESOURCE ||--o{ BOOKING : "is reserved by"

    MEMBER {
        int member_id PK
    }
    RESOURCE {
        int resource_id PK
        string name UK
        string resource_type
    }
    BOOKING {
        int booking_id PK
        int member_id FK
        int resource_id FK
        timestamp starts_at
        timestamp ends_at
        string status
        timestamp created_at
        timestamp cancelled_at
        int legacy_booking_id UK
    }
```

**Rules not visible in the diagram**

- **RESOURCE:** `resource_type` is ROOM or DESK.
- **BOOKING** is one reservation of one resource, for one or more **whole hours**. `starts_at` and `ends_at` are on the hour, and `ends_at` is after `starts_at`.
- **No double booking:** two CONFIRMED bookings of the same resource can never overlap in time. The database refuses the second one (BR01).
- `status` is CONFIRMED or CANCELLED. `cancelled_at` is set only when cancelled. A cancelled booking is kept for disputes, but it no longer holds the slot or counts as usage.
- `legacy_booking_id` is the row number in `bookings.csv`, for imported bookings only.

---

## 4. Billing

```mermaid
erDiagram
    MEMBER ||--o{ INVOICE : "is billed by"
    COMPANY |o--o{ INVOICE : "is billed on"
    INVOICE ||--|{ INVOICE_LINE : "itemises"
    PLAN_VERSION |o--o{ INVOICE_LINE : "is charged on"

    MEMBER {
        int member_id PK
    }
    COMPANY {
        int company_id PK
    }
    PLAN_VERSION {
        int plan_version_id PK
    }
    INVOICE {
        int invoice_id PK
        string invoice_no UK
        int member_id FK
        int billed_to_company_id FK
        date billing_month
        date issued_on
        string status
    }
    INVOICE_LINE {
        int invoice_line_id PK
        int invoice_id FK
        int line_no
        string line_type
        int plan_version_id FK
        string description
        int quantity
        decimal unit_price
    }
```

**Rules not visible in the diagram**

- **INVOICE** is one member's bill for one month. `billing_month` is the first day of the month.
- `status` is DRAFT, ISSUED, PAID or VOID. An issued invoice is never edited; it is voided and replaced.
- `billed_to_company_id` is the company invoiced, if any, **frozen at issue**. If the member later changes employer, old invoices still show who was billed.
- **INVOICE_LINE** is one charge: `line_type` is PLAN_FEE or EXTRA_ROOM_HOURS. `(invoice_id, line_no)` is unique.
- `unit_price` is the **price agreed at the time**, copied onto the line. The link to PLAN_VERSION shows which terms it was based on. Together they let an old invoice explain itself (Q4).
- The invoice total is **not stored**: it is the sum of quantity × unit price over the lines.

---

## 5. People, notes and audit

```mermaid
erDiagram
    STAFF ||--o{ NOTE : "writes"
    STAFF ||--o{ AUDIT_EVENT : "is accountable for"
    MEMBER |o--o{ NOTE : "is described by"
    COMPANY |o--o{ NOTE : "is described by"

    STAFF {
        int staff_id PK
        string full_name
        string email UK
        boolean is_active
        boolean is_legacy_account
    }
    MEMBER {
        int member_id PK
    }
    COMPANY {
        int company_id PK
    }
    NOTE {
        int note_id PK
        int member_id FK
        int company_id FK
        int author_staff_id FK
        string body
        timestamp created_at
    }
    AUDIT_EVENT {
        int audit_event_id PK
        string table_name
        string record_key
        string action
        int staff_id FK
        timestamp changed_at
        string old_values
        string new_values
    }
    IMPORT_ISSUE {
        int import_issue_id PK
        string source_file
        string source_record_ref
        string issue_type
        string detail
        string original_row
        string resolution_status
    }
```

**Rules not visible in the diagram**

- **STAFF:** `is_legacy_account` is true only for the imported "Manager" account. Staff are never deleted, only deactivated, so old audit events keep a real person.
- **NOTE** is about **exactly one** of a member or a company, never both and never neither.
- **AUDIT_EVENT** is one change to an audited row. `action` is INSERT, UPDATE or DELETE. `staff_id` is **required**: no change without an accountable person. `old_values` and `new_values` hold the row before and after the change.
- **IMPORT_ISSUE** has no relationships, on purpose (see the overview). `original_row` is the source row copied exactly as found. `resolution_status` is OPEN or RESOLVED.

---

## Differences from the database as built

The database follows this model. During the build, three columns were added: `invoice_line.line_amount` (calculated by the database), `resource.is_active` (retire a room without deleting it) and `import_issue.created_at`.
