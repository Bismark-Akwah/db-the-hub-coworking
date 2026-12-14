-- =============================================================================
-- The Hub Coworking: answers to BUSINESS_QUESTIONS.md
-- File: sql/06_answer_business_questions.sql   (read-only; run any time after build_all.sql)
--
--   docker exec labdb psql -U postgres -d hub_coworking -f /tmp/sql/06_answer_business_questions.sql
--
-- "Today" is 2025-02-28 and "last month" is February 2025 (BUSINESS_QUESTIONS.md).
-- The query behind each answer is the function named in it: sql/05_business_queries.sql.
-- =============================================================================

SET search_path = hub, public;
\pset footer off

\echo
\echo '== Q1. How well is each room used? (February 2025) =='
-- Every room's confirmed booked hours as a share of its weekday 09:00-17:00 hours, unbooked rooms included at 0%.
SELECT * FROM room_utilisation(DATE '2025-02-01');

\echo
\echo '== Q2. How much revenue does each member bring? (January and February 2025, GHS) =='
-- Issued or paid invoice amounts per member, one column per month, a member with no invoice shows 0, plus a total row.
SELECT coalesce(member_name, 'TOTAL')                                         AS member,
       sum(invoiced_amount) FILTER (WHERE billing_month = DATE '2025-01-01') AS january,
       sum(invoiced_amount) FILTER (WHERE billing_month = DATE '2025-02-01') AS february,
       sum(invoiced_amount)                                                   AS total
FROM member_revenue(DATE '2025-01-01', DATE '2025-02-01')
GROUP BY GROUPING SETS ((member_id, member_name), ())
ORDER BY grouping(member_id), total DESC, member;

\echo
\echo '== Q3. Which members are barely using what they pay for? (February 2025) =='
-- Members with fewer confirmed room hours in February than their plan includes, those who booked nothing shown with 0.
SELECT * FROM underused_members(DATE '2025-02-01');

\echo
\echo '== Q4a. Reconstruct Zainab Musah''s January invoice =='
-- The invoice, each line with the plan version and price charged, and the plan she held on the issue date.
\x on
SELECT *
FROM invoice_reconstruction((
    SELECT i.invoice_no FROM invoice i JOIN member m ON m.member_id = i.member_id
    WHERE m.full_name = 'Zainab Musah' AND i.billing_month = DATE '2025-01-01' AND i.status <> 'VOID'));

\echo
\echo '== Q4b. Why does it differ from her February invoice? =='
-- January and February side by side, the difference, and the recorded plan change (and who recorded it) that explains it.
SELECT *
FROM invoice_comparison(
    (SELECT i.invoice_no FROM invoice i JOIN member m ON m.member_id = i.member_id
     WHERE m.full_name = 'Zainab Musah' AND i.billing_month = DATE '2025-01-01' AND i.status <> 'VOID'),
    (SELECT i.invoice_no FROM invoice i JOIN member m ON m.member_id = i.member_id
     WHERE m.full_name = 'Zainab Musah' AND i.billing_month = DATE '2025-02-01' AND i.status <> 'VOID'));
\x off

\echo
\echo '== Q5. Which plan was Bright Asare on, on 2025-01-10? =='
-- Bright's plan and its terms on 2025-01-10, taken from the membership period that contains the date.
SELECT * FROM plan_on_date(DATE '2025-01-10') WHERE member_name = 'Bright Asare';

\echo
\echo '== Q5 (all members). Plan held by every member on 2025-01-10 =='
-- The same query for every member, showing that it answers for anyone, on any date.
SELECT * FROM plan_on_date(DATE '2025-01-10');
