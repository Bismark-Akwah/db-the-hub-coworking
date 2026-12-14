# The Hub Coworking: Database Fundamentals Lab

A PostgreSQL database for The Hub, a coworking space that kept its bookings, plans and invoices in spreadsheets. It replaces those exports with a model that:

- **refuses a double-booked room or desk** inside the database, even when two people book at the same moment;
- **keeps history**: which plan every member was on, on any date, and what each invoice charged and why;
- **records who changed** bookings, prices, memberships and invoices;
- **answers the five business questions** in parameterised SQL, checked against answers worked out by hand;
- has a **Java JDBC layer** for members and bookings, with a runnable demo;
- adds one improvement: an **automated monthly billing run** that reproduces all 16 legacy invoices exactly.

Everything below was run and verified on PostgreSQL 17.12 (Docker container `labdb`), JDK 25 and Maven 3.

## The answers (February 2025, "today" = 2025-02-28)

| # | Question | Answer |
|---|---|---|
| 1 | How well is each room used? | Room A 6 of 160 hours (3.75%), Room B 14 of 160 (8.75%) |
| 2 | Revenue per member, January and February | 8,200 and 7,600 GHS. Zainab 900 then 300; everyone else the same both months |
| 3 | Members using less than their plan includes | 7 members, led by Efua (0 of 30 hours) and Bright (4 of 30). Naa used exactly 4 of 4, so she is not included |
| 4 | Zainab's January invoice, and why February differs | INV-003: RESIDENT at 900 GHS, matching her membership history. February is 600 less because she moved to FLEX on 2025-02-01, recorded by Manager (legacy import) |
| 5 | Bright Asare's plan on 2025-01-10 | RESIDENT (STUDIO from 2025-01-15) |

The double booking in the data is **Room A, 2025-02-20 11:00**, booked by both Nii Armah (row 44) and Zainab Musah (row 45). The earlier entry was kept and the later one was rejected into the import-issue register (AMB-01). The database now makes a repeat impossible.

## Repository map

| Path | What it is |
|---|---|
| [MODEL.md](MODEL.md) | Requirements, ambiguity log (30 decisions), expected answers, conceptual and logical ERDs, business rules |
| [docs/01-source-data-investigation.md](docs/01-source-data-investigation.md) | What is wrong with the source data, row by row |
| [docs/02-physical-design.md](docs/02-physical-design.md) | Types, constraints, audit, normalisation to 3NF, indexes |
| [docs/03-data-migration.md](docs/03-data-migration.md) | How the CSVs were loaded, and the 12-row issue register |
| [docs/04-business-queries.md](docs/04-business-queries.md) | Each query: approach, key joins, results, edge cases |
| [docs/05-java-data-access.md](docs/05-java-data-access.md) | The JDBC layer's design and tests |
| [docs/06-improvement-billing-run.md](docs/06-improvement-billing-run.md) | The improvement: business case, design, evidence |
| [docs/07-design-rationale.md](docs/07-design-rationale.md) | **Why** it is designed this way: modelling, normalisation, history, virtual office, notes |
| `sql/01` to `07` | Schema, rules and audit, reference data, import, queries, answers, billing run |
| `sql/tests/` | Four SQL test suites (142 checks), each rolled back |
| `java/` | Maven project: DAOs, tests, demo |
| `data/` | The original CSV exports, unchanged |

## How to run it

All commands work in **CMD and PowerShell**. Run them from the project folder unless a step says otherwise.

### 1. Check the database server

```
docker ps --filter name=labdb
```

The `labdb` container should be **Up**, publishing PostgreSQL on a host port. On the machine this was built on, that port is **5433**: a separate PostgreSQL 18 Windows service already uses 5432. Run `docker port labdb` to see yours. The SQL steps below use `docker exec`, so they work whatever the port is; only the Java step needs it.

If the container is stopped, start it (your data is kept in its volume):

```
docker start labdb
```

### 2. Create the database (first time only)

```
docker exec labdb psql -U postgres -tAc "SELECT 1 FROM pg_database WHERE datname = 'hub_coworking'"
```

If that prints nothing, create it:

```
docker exec labdb psql -U postgres -c "CREATE DATABASE hub_coworking"
```

### 3. Build and load everything

```
docker cp sql labdb:/tmp/
docker cp data labdb:/tmp/
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/build_all.sql
```

The last line ends with `Build complete.`. It builds steps 1 to 6: schema, rules and audit, reference data, legacy import, queries and billing run.

**Re-running it resets the `hub` schema**, the project's tables and data, and loads the CSVs again. It doesn't touch other databases or the Docker volume. On a re-run, PostgreSQL first prints `NOTICE: drop cascades to ...` for each object it replaces; that is expected.

### 4. See the answers

```
docker exec labdb psql -U postgres -d hub_coworking -f /tmp/sql/06_answer_business_questions.sql
```

### 5. Run the SQL tests

```
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/01_constraint_tests.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/02_import_reconciliation.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/03_business_query_tests.sql
docker exec labdb psql -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -q -f /tmp/sql/tests/04_billing_run_tests.sql
```

Each prints one `PASS` line per check and ends with "All ... passed. Rolling back". The expected counts are 61, 24, 32 and 25. Every suite runs inside a transaction that is rolled back, so the tests never change the data. A failure prints `FAIL` and stops the suite.

### 6. Java: tests and demo

The connection settings are in `java/src/main/resources/database.properties`. The default is `jdbc:postgresql://localhost:5433/hub_coworking`, user `postgres`, password `lab`. If your port differs, set the environment variable `HUB_DB_URL` rather than editing the file.

```
cd java
mvn test
mvn -q compile exec:java
```

`mvn test` runs 28 integration tests against the database, each rolled back. The demo walks through create, read, update and delete for members and bookings, and shows the database refusing a duplicate email, a double booking, a weekend booking, a change with no staff member, and deleting a member with history. Then it removes its own data.

### 7. Try the billing run (optional)

```
docker exec -it labdb psql -U postgres -d hub_coworking
```

Then, inside psql:

```sql
SELECT * FROM billing_preview('2025-02-01');      -- reproduces February's invoices
BEGIN;
INSERT INTO staff (full_name, email) VALUES ('You', 'you@hub.test');
SELECT set_actor((SELECT staff_id FROM staff WHERE email = 'you@hub.test'));
SELECT * FROM generate_monthly_invoices('2025-03-01');
ROLLBACK;                                          -- or COMMIT to keep the drafts
```

## Key design points

- **Double booking is impossible.** An exclusion constraint on (resource, time range) applies to confirmed bookings. It was tested with two concurrent sessions: the second waits, then is refused.
- **History is data, not a log.** Memberships are dated periods, and prices are dated versions. Invoice lines snapshot the price they charged. An append-only audit trail, filled by triggers, records who changed what.
- **The database enforces the business rules** (opening hours, whole hours, invoice lifecycle, required staff actor), so they hold for every client.
- **Source data is preserved.** Nothing inconvenient was deleted. Rejected or corrected rows are in `import_issue`, with the original row and the reason.
- **The virtual office is added as data**: a plan with entitlements to BUSINESS_ADDRESS and MAIL_HANDLING. No schema change is needed.
- **Notes stay in PostgreSQL.** Rules hidden in notes (Linda's "invoice the company") became columns.

Full reasoning: [docs/07-design-rationale.md](docs/07-design-rationale.md).

---

## Original starter notes

The section below is the starter README as provided with the lab, kept unchanged for reference. Its Docker command publishes port 5432. On the machine this project was built on, the existing `labdb` container publishes **5433**, as described above.

> # The Hub Coworking: Data and Business Questions
>
> Starter materials for the **Database Fundamentals** applied lab. Read the lab brief
> alongside these files; it explains the business and how your work is assessed.
> There is no starter code: you design and build the database from the brief.
>
> ## What you are given
>
> - `data/bookings.csv`, `data/invoices.csv`, `data/plans.csv`, `data/plan_changes.csv`: today's records.
> - `BUSINESS_QUESTIONS.md`: the questions your database and SQL must answer, and the
>   rule it must enforce. Your schema and queries are checked against it.
>
> The files are exports from how the business keeps its records today. They are messy
> on purpose. Read them before you design anything: they show what goes wrong when the
> data lives this way.
>
> ## Setting up PostgreSQL
>
> The lab uses **PostgreSQL**. The quickest setup is Docker:
>
> ```bash
> docker run --name labdb -e POSTGRES_PASSWORD=lab -p 5432:5432 -d postgres:17
> ```
>
> Then connect with any client (psql, IntelliJ's database tool, DBeaver) to
> `localhost:5432`, user `postgres`, password `lab`. Load the CSV files with your
> client's import tool or with `\copy` in psql.
>
> ## What you hand in
>
> See the lab brief for the full list. In short:
>
> 1. **MODEL.md**, committed before you write any schema: your draft ERD and your
>    ambiguity log. Your reviewer reads it, and when it was committed, in the live review.
> 2. Your schema (DDL) and seed-data scripts. Your constraints must make a double-booked room or desk impossible.
> 3. Your SQL answers to every question in `BUSINESS_QUESTIONS.md`, each with a one-line note.
> 4. A Java data-access layer over JDBC for two of your entities, with full create, read,
>    update and delete and a small runnable demo. Every query must use parameters: never
>    build SQL by pasting values into a string.
> 5. Your design rationale and one improvement beyond the brief.
