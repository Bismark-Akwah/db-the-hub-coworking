# Stage 6: Business Queries

Status: implemented and verified against PostgreSQL 17.12. All results below are actual output from `sql/06_answer_business_questions.sql`.

| File | What it does |
|---|---|
| [sql/05_business_queries.sql](../sql/05_business_queries.sql) | One parameterised SQL function per question; the function body **is** the query, with a one-line note above it |
| [sql/06_answer_business_questions.sql](../sql/06_answer_business_questions.sql) | Answers the questions exactly as asked (February 2025, Zainab, Bright on 2025-01-10) |
| [sql/tests/03_business_query_tests.sql](../sql/tests/03_business_query_tests.sql) | 32 checks: the real answers against MODEL.md section 4, plus edge cases; rolled back |

Run:

```
docker cp sql labdb:/tmp/
docker exec labdb psql -U postgres -d hub_coworking -f /tmp/sql/06_answer_business_questions.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/03_business_query_tests.sql
```

---

## Why functions instead of plain SELECT statements

The questions are asked for one month, one member and one date, but they are really reusable reports. Writing each query as a function with parameters means:

- **The tests run the exact SQL that answers the questions**, only against different data. With plain SELECTs, the tests would need a copy of each query, and a copy can drift from the original without anyone noticing.
- The reports work for **any** month, member or date. The Java layer can call them too.
- `BEGIN ATOMIC` (SQL-standard function body) makes PostgreSQL parse and check each query **when it is created**. A typo fails at build time, and a column a report depends on cannot be dropped by accident.

Each function's body is an ordinary `SELECT`, readable on its own. The comment above it is its one-line note.

## Conventions shared by all queries

| Convention | Why |
|---|---|
| A month is `starts_at >= first day AND starts_at < first day of next month` | Half-open: no booking is counted in two months, none falls between them, and it works for every month length |
| Hours = `ends_at - starts_at`, **CONFIRMED** bookings only | Bookings can be several hours (AMB-18); cancelled ones don't count (AMB-20) |
| The plan "for" a month is the plan held on its **last day** | The same rule the invoices follow (AMB-13, AMB-22), so usage and billing agree |
| Revenue = **ISSUED or PAID** invoices | Drafts aren't invoiced yet; void invoices were cancelled (AMB-15) |

---

## Q1. How well is each room used?

**One-line note:** for **every** room, confirmed hours booked in the month divided by its weekday 09:00 to 17:00 hours, with rooms nobody booked shown as 0%.

**Approach.** Generate every day of the month, keep Monday to Friday, multiply by 8: that's capacity (AMB-25). Start from **all rooms** and `LEFT JOIN` the month's confirmed bookings. Sum the hours; `coalesce(..., 0)` turns "no bookings" (NULL) into 0.

**The join that matters.** The booking filters (status, month) are in the `ON` clause, not in `WHERE`. A `WHERE` condition on `b.status` is false for a room with no bookings (its `b` columns are NULL), so the room is thrown away and the `LEFT JOIN` silently becomes an inner join. Verified on the database with an unbooked Room C added:

| Version | Rows returned |
|---|---|
| Filters in `WHERE` (wrong) | Room A 6, Room B 14 (**Room C silently missing**) |
| `room_utilisation()`, filters in `ON` (right) | Room A 6, Room B 14, **Room C 0** |

**Result (February 2025):**

| room | booked_hours | available_hours | utilisation_pct |
|---|---:|---:|---:|
| Room A | 6 | 160 | 3.75 |
| Room B | 14 | 160 | 8.75 |

Room A is 6, not 7: booking 45 was rejected as a double booking (AMB-01). Why the result can't exceed 100%: the exclusion constraint makes overlapping confirmed bookings impossible, and the opening-hours CHECK keeps every booking inside the hours counted as capacity.

**Edge cases tested:** room never booked (0%, B01); 2-hour booking counted as 2 (B02); cancelled booking ignored (B03); desks excluded (B04); March has 168 hours and counts its own booking (B05); a month with no bookings still lists every room (B06).

---

## Q2. How much revenue does each member bring?

**One-line note:** for **every** member and every month in the range, the amount invoiced (issued or paid; drafts and void excluded), 0 if none.

**Approach.** `CROSS JOIN` every member with every month in the range, so each member-month pair exists even without an invoice. `LEFT JOIN` the invoice totals from the view `invoice_summary` (sum of lines, never stored). The answer script pivots months into columns with `FILTER`, and `GROUPING SETS` adds a total row.

**Why the cross join.** A plain `member LEFT JOIN invoice` would show a member with no invoices once, with a NULL month. They would vanish as soon as you filter or pivot by month. The cross join makes "member X, February, 0" a real row.

**Result (GHS):**

| member | january | february | total |
|---|---:|---:|---:|
| Bright Asare | 2,000 | 2,000 | 4,000 |
| Efua | 2,000 | 2,000 | 4,000 |
| Linda Owusu | 900 | 900 | 1,800 |
| Nii Armah | 900 | 900 | 1,800 |
| Tunde Bello | 900 | 900 | 1,800 |
| Zainab Musah | 900 | 300 | 1,200 |
| Kojo Anane | 300 | 300 | 600 |
| Naa Dedei | 300 | 300 | 600 |
| **TOTAL** | **8,200** | **7,600** | **15,800** |

Linda's invoices are addressed to Owusu & Co but still count as revenue from Linda: the question asks per member.

**Edge cases tested:** void invoice excluded (B12); draft replacement not counted until issued (B13); issued replacement counted once, so the month is 7,600, not 7,900 (B14); a member with no invoices listed with 0 (B21).

---

## Q3. Which members are barely using what they pay for?

**One-line note:** members whose confirmed **room** hours in the month are fewer than the room hours included in the plan they hold on the month's last day, with members who booked nothing counted as 0 hours.

**Approach.**
1. Sum each member's confirmed room hours for the month **first** (CTE `room_use`).
2. Find each member's membership on the month's last day (`daterange @> last_day`), then the plan's terms in force that day (`plan_version_period`).
3. `LEFT JOIN` the usage, `coalesce` to 0, keep rows where used < included.

**Joins and conditions that matter.**
- **Usage is joined with `LEFT JOIN`**, so Efua, who booked nothing, appears with 0 of 30. An inner join would hide exactly the members this question is looking for.
- **Usage is aggregated before joining.** Joining raw bookings to memberships and plan versions and then summing risks counting a booking once per matching row.
- **Membership is joined with an inner `JOIN`** on purpose: a member with no plan has no allowance to under-use.
- **Only room bookings count** (AMB-21), and **"fewer than" is strict**: Naa used 4 of 4 and is not listed.

**Result (February 2025):**

| member | plan | included | used | unused | used % |
|---|---|---:|---:|---:|---:|
| Efua | STUDIO | 30 | 0 | 30 | 0.0 |
| Bright Asare | STUDIO | 30 | 4 | 26 | 13.3 |
| Tunde Bello | RESIDENT | 10 | 1 | 9 | 10.0 |
| Nii Armah | RESIDENT | 10 | 3 | 7 | 30.0 |
| Linda Owusu | RESIDENT | 10 | 5 | 5 | 50.0 |
| Zainab Musah | FLEX | 4 | 1 | 3 | 25.0 |
| Kojo Anane | FLEX | 4 | 2 | 2 | 50.0 |

Ordered by unused hours, so the biggest gap between what's paid for and what's used comes first.

**Edge cases tested:** cancelled hour no longer counts (B07); reaching the allowance exactly removes a member (B08); desk hours ignored (B09); a mid-month plan change uses the plan held on the last day (B11); a 0-hour plan such as virtual office is never "under-used" (B20).

---

## Q4. Reconstruct Zainab Musah's January invoice, and explain the difference from February

Two queries, because the question has two parts.

### Q4a. `invoice_reconstruction(invoice_no)`

**One-line note:** an invoice's header and every line with the plan version and unit price it charged, plus the plan the member held on the issue date as an independent cross-check from the membership history.

**Approach.** Invoice, then lines, then the plan version each line points to, then its plan. A `LEFT JOIN LATERAL` independently looks up the membership that contained the issue date. The two answers come from **different sources**: what the invoice **recorded** at the time, and what the membership **history** says. If they ever disagreed, that would itself be a finding in a dispute.

**Result:**

| field | value |
|---|---|
| invoice_no | INV-003 |
| billed_to | Zainab Musah |
| billing_month / issued_on | 2025-01-01 / 2025-01-31 |
| status | PAID |
| line 1 | PLAN_FEE, "Resident plan monthly fee, January 2025" |
| plan_charged / version from | RESIDENT / 2025-01-01 |
| quantity x unit_price = amount | 1 x 900.00 = 900.00 |
| invoice_total | 900.00 |
| plan_held_on_issue_date | RESIDENT (agrees) |

### Q4b. `invoice_comparison(invoice_a, invoice_b)`

**One-line note:** two invoices of the same member side by side (total, plan and fee charged), the difference, and the recorded plan change between their issue dates, with who recorded it, that explains the difference.

**Approach.** Each invoice's total and plan-fee line. A `LEFT JOIN LATERAL` finds a membership that **started between the two issue dates**. The audit trail supplies who recorded it. A `CASE` turns this into a sentence, telling apart a **plan change**, a **price change** on the same plan, and a difference that comes only from **extra room hours**.

**Result:**

| field | value |
|---|---|
| INV-003 | 900.00, RESIDENT at 900.00 |
| INV-004 | 300.00, FLEX at 300.00 |
| difference | -600.00 |
| plan_changed_on | 2025-02-01 |
| change_recorded_by | Manager (legacy import) |
| explanation | Plan changed from RESIDENT (900.00 GHS a month) to FLEX (300.00 GHS a month) on 2025-02-01, recorded by Manager (legacy import). |

**Edge cases tested:** company-addressed invoice shows the company (A08); invoices of two different members are not compared (A09); a price change on the same plan is explained as a price change (B16); an old invoice keeps its old price after a price rise (B17).

---

## Q5. Which plan was a member on, on a given date?

**One-line note:** for **every** member, the plan whose membership period contains the date and that plan's terms on that date, with no plan shown if none is recorded.

**Approach.** Every member, `LEFT JOIN` the membership whose half-open period `[valid_from, valid_to)` contains the date (`@>`), then the plan and the price version in force on that date.

**Why half-open matters.** Bright changed on 2025-01-15. His RESIDENT period is `[2025-01-01, 2025-01-15)` and STUDIO is `[2025-01-15, )`. On the 14th only RESIDENT matches; on the 15th only STUDIO. With inclusive ends on both sides, the 15th would match **both** periods and the member would appear twice.

**Result (Bright Asare, 2025-01-10):**

| member | plan | held_from | held_until_excl | monthly_fee | included_room_hours |
|---|---|---|---|---:|---:|
| Bright Asare | RESIDENT | 2025-01-01 | 2025-01-15 | 900.00 | 10 |

The answer script also lists every member for the same date, showing Zainab still on RESIDENT on 2025-01-10.

**Edge cases tested:** the day before and the day of a change (A10); a date before any recorded plan lists everyone with no plan, rather than guessing (A11); mid-month change (B10); same plan, different price on different dates (B15); virtual-office member, and a member who has no plan yet (B19).

---

## Questions that include people or things with no activity

The brief requires "at least one" query that keeps people or things with no activity. Four do:

| Query | Who has no activity | How they are kept |
|---|---|---|
| Q1 | Rooms nobody booked | `resource LEFT JOIN booking`, filters in `ON` |
| Q2 | Members with no invoice in a month | `member CROSS JOIN months LEFT JOIN invoice_summary` |
| Q3 | Members who booked nothing (Efua) | `LEFT JOIN` to aggregated usage, `coalesce(..., 0)` |
| Q5 | Members with no plan on that date | `member LEFT JOIN membership` |
