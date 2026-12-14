# The Hub Coworking: Business Questions

Your database is built to answer these questions. Treat **today as 2025-02-28**;
"last month" means February 2025. Rooms and desks are booked in whole hours.

## The rule your database must enforce

**A room or desk can never be booked twice for the same hour.** The database itself must
refuse the second booking; this cannot be left to the application to remember. The data you
were given already contains a double-booked room. Part of your job is to find it and make it
impossible.

## Questions your SQL must answer

1. **How well is each room used?** For every room, the hours booked in February as a share of
   the hours it was available (weekdays, 09:00 to 17:00). Include rooms nobody booked.
2. **How much revenue does each member bring?** Invoiced amounts per member for January and
   February.
3. **Which members are barely using what they pay for?** Members who booked fewer hours in
   February than their plan includes.
4. **Reconstruct an invoice, for a dispute.** Zainab Musah's January invoice: the plan she was
   on when it was raised, and why the amount differs from February's.
5. **Which plan was a member on, on a given date?** For example, Bright Asare on 2025-01-10.

## Files

- `data/bookings.csv`: the bookings export, one row per booked hour. Each row repeats the
  member's details and notes. The plan column always shows the member's current plan.
- `data/invoices.csv`: the invoices raised.
- `data/plans.csv`: the plans, their monthly fees and included room hours.
- `data/plan_changes.csv`: the manager's log of plan changes.
