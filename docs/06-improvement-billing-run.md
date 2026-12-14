# Stage 8: Improvement - Automated Monthly Billing Run

Status: implemented and verified against PostgreSQL 17.12. The billing rules reproduce all 16 legacy invoices exactly. 25 dedicated tests pass, and a two-session race test confirms concurrent runs can't collide.

| File | What it does |
|---|---|
| [sql/07_billing_run.sql](../sql/07_billing_run.sql) | `billing_preview(month)` and `generate_monthly_invoices(month)` |
| [sql/tests/04_billing_run_tests.sql](../sql/tests/04_billing_run_tests.sql) | 25 checks: history reproduced, plus new-month edge cases; rolled back |

## The business problem

Invoices were produced by hand, and three things followed from that:

1. **Disputes nobody could settle from the records.** Zainab's January and February invoices differed by 600 GHS. Before this project, nothing linked an invoice to the plan she actually held, so the only way to answer her was to ask whoever typed it. That is the dispute in Q4.
2. **Revenue the price list promises but nobody collects.** Every plan has an extra-room-hour fee (FLEX 60, RESIDENT 50, STUDIO 40 GHS). None of the 16 legacy invoices has an extra-hours line. A FLEX member using 10 hours instead of the 4 included would owe 360 GHS more than their 300 GHS fee, and the manual process had no way to notice.
3. **Missed or double invoices.** Nothing checked that every member was invoiced exactly once a month.

## Why this improvement, out of the possible ones

| Candidate | Why not chosen |
|---|---|
| Under-use alerts for account managers | Q3 already answers this; a scheduled report adds little new value |
| Room waiting list / booking requests | Rooms run at 4 to 9% utilisation (Q1), so demand isn't the constraint |
| Online member self-service | A front end, outside a database lab's scope |
| **Billing run (chosen)** | Fixes a real dispute, collects revenue already priced in, and is provable against history |

The billing run also needs **no new tables and no new rules**. It uses the agreed rules (AMB-13 plan on the last day, AMB-21 room hours only, BR08 company billing) and the structures from Stages 3 and 4: effective-dated memberships and plan versions, the invoice lifecycle, and the audit trail. It is a direct payoff of modelling history properly.

## How it works

### `billing_preview(month)`: read-only, explainable

For each member **holding a plan on the month's last day**, the preview returns:

- **line 1, PLAN_FEE**: the plan's monthly fee in force that day;
- **line 2, EXTRA_ROOM_HOURS**, only if confirmed **room** hours in the month exceed the plan's included hours: the extra hours times that plan version's extra-hour fee.

Each line also carries the plan, the hours used and the hours included, so a manager can see **why** each amount is what it is before anything is written.

### `generate_monthly_invoices(month)`: creates DRAFT invoices

```sql
SELECT hub.set_actor(<staff_id>);                        -- who runs the billing
SELECT * FROM hub.generate_monthly_invoices('2025-03-01');
-- review the drafts, fix anything, then issue:
UPDATE hub.invoice SET status = 'ISSUED', issued_on = '2025-03-31'
WHERE billing_month = '2025-03-01' AND status = 'DRAFT';
```

| Design choice | Reason |
|---|---|
| Creates **DRAFT** invoices only | A person reviews before anything reaches a member. Issuing locks the invoice (Stage 4 rules). |
| **Safe to re-run** | Members with a non-void invoice for the month are skipped. A second run only fills gaps, and the partial unique index refuses duplicates anyway. |
| **Needs an acting staff member** | Invoices are audited. With no actor, the run is refused (HB001) before doing any work. |
| **Lines copy the price** (`unit_price`) and point to the plan version | A later price change never alters an existing invoice (G17). Q4 can still reconstruct each invoice. |
| **Invoice numbers: max + 1 under a table lock**, not a sequence | A sequence burns numbers whenever a run fails or rolls back, leaving gaps that auditors ask about. The lock makes concurrent runs wait their turn (proven below). |
| Numbers widen past 999 (`INV-1000`) | A fixed `lpad(..., 3)` would silently cut 1000 to `INV-100` and clash. G14 tests this. |

## Verification

### 1. The rules reproduce history exactly

For January and February 2025, the preview was compared **line by line** with the 16 legacy invoices, in both directions: member, billed-to company, line type, plan version, quantity and price.

| Month | Preview lines | Preview total | Legacy total | Mismatches |
|---|---:|---:|---:|---:|
| January 2025 | 8 | 8,200 | 8,200 | **0** |
| February 2025 | 8 | 7,600 | 7,600 | **0** |

This includes the hard cases: Bright's mid-January change to STUDIO, Zainab's move to FLEX on 1 February, and Linda billed to Owusu & Co. A rule set that matches every historical invoice is strong evidence that the automated invoices will match what the business expects.

### 2. Dedicated tests (25 checks, all rolled back)

| Area | What is checked |
|---|---|
| History (P01 to P05) | both months match; Bright billed STUDIO for January; Naa at exactly 4 of 4 hours has no extra line; the preview writes nothing |
| Extra hours (P06, P07, G03) | 6 room hours on a 4-hour plan gives 2 x 60 = 120; desk and cancelled hours are ignored; exactly at the allowance means no charge |
| Plan and price changes (P08, G16, G17) | mid-month change billed at the last-day plan; a price rise on 15 April applies to April; March drafts keep the old price |
| Generator (G01, G02, G04 to G07) | already-invoiced months produce nothing; 8 drafts numbered in name order; company billing; drafts equal the preview; re-run is a no-op; every invoice audited |
| Correction workflow (G08 to G11) | delete a disputed draft, fix the booking, re-run: only that invoice is regenerated; the gap is explained by the audit DELETE; drafts aren't revenue until issued; issued invoices are locked |
| Refusals and limits (G12 to G15) | no actor gives HB001 and nothing is created; numbers go past 999; a member with no plan is not billed |

### 3. Concurrency: two runs at the same moment

Session A started a March run, held its transaction open for 3 seconds, then rolled back. Session B started the same run 1 second later:

```
A created 8 invoices, first INV-017 at 02:03:53
B starts its run at 02:03:54
A rolls back at 02:03:56
B created 8 invoices, INV-017 to INV-024 at 02:03:56
```

B **waited** for A's lock instead of creating duplicates or clashing numbers. Because A rolled back, B reused INV-017: a rolled-back run consumes no numbers. Both sessions were rolled back, so the database still holds its 16 invoices.

### 4. Nothing else broke

After rebuilding from clean, all suites pass: 61 constraint, 24 reconciliation, 32 query and 25 billing checks (142 in total), plus the 28 Java tests.

## Limitations and open business decisions

- **A member who leaves mid-month is not billed for that month.** This is the direct consequence of AMB-13 (bill the plan held on the last day, no proration), which the legacy invoices also follow. It's a possible revenue leak, so the business should confirm it. If proration is wanted, only `billing_preview` changes: split the month by membership period. The generator and tests structure stay the same.
- **Extra hours are counted when the run happens.** A booking cancelled after drafting doesn't update the draft. The correction workflow (delete the draft, re-run) handles it, as G08 shows.
- **January extra hours couldn't be validated**, because the legacy data has no January bookings (Stage 1). January's plan fees were validated; the extra-hours logic is validated on test data (P06, G03).
- **The run briefly blocks invoice writes** (not reads) while it executes. For eight members that's milliseconds. A run at month end is the normal batch pattern.
- **Issuing stays manual on purpose.** Automating it would remove the human check that the business currently relies on.
