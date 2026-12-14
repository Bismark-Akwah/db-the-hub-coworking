# Stage 7: Java Data-Access Layer (JDBC)

Status: implemented and verified against PostgreSQL 17.12 in the `labdb` container. 28 JUnit integration tests pass, and the demo runs end to end and can be run repeatedly. Afterwards all 117 SQL checks still pass.

## What was built

Full create, read, update and delete for two entities, **Member** and **Booking**, using plain JDBC: `PreparedStatement` only, try-with-resources everywhere, no ORM and no framework. The only runtime dependency is the PostgreSQL JDBC driver.

**Why these two entities.** Member is the simple case: unique email, an optional company, and history that blocks deletion. Booking is where the business rules live: no double booking, opening hours, whole hours, cancellation, and an audit trail. Together they exercise every kind of refusal the database can give.

```
java/
  pom.xml                                   Java 21, PostgreSQL driver 42.7.7, JUnit 5
  src/main/resources/database.properties    URL (port 5433), user, password; env overrides
  src/main/java/com/thehub/coworking/
    db/Database.java                        connections, transactions, acting staff member
    db/DataAccessException.java             SQLSTATE -> business reason
    model/Member.java, Booking.java, BookingStatus.java   immutable records
    dao/MemberDao.java                      CRUD for hub.member
    dao/BookingDao.java                     CRUD + cancel for hub.booking
    demo/HubDemo.java                       runnable walkthrough
  src/test/java/com/thehub/coworking/
    RolledBackTest.java                     one rolled-back transaction per test
    dao/MemberDaoTest.java   (10 tests)
    dao/BookingDaoTest.java  (14 tests)
    db/DatabaseTest.java     (4 tests)
```

## How to run

The `labdb` container must be running, with the schema built (see `sql/build_all.sql`). From the `java` folder, in CMD or PowerShell:

```
mvn test
mvn -q compile exec:java
```

The first command runs the 28 integration tests and the second runs the demo. To use different connection details without editing the file, set `HUB_DB_URL`, `HUB_DB_USER` and `HUB_DB_PASSWORD`.

**Port 5433, not 5432.** On this machine, port 5432 belongs to a separate PostgreSQL 18 Windows service. A URL with 5432 would connect to the wrong server and fail to find `hub_coworking`. `DatabaseTest` checks that the URL and `current_database()` are the right ones.

## Design decisions

### 1. The caller owns the transaction, not the DAO

Every DAO method takes a `Connection` as its first parameter and never commits, rolls back or closes it. `Database.inTransaction(work)` opens the connection, turns off auto-commit, runs the work, commits, and on any exception rolls back and rethrows.

**Why.** A business operation often spans several DAO calls that must succeed or fail together. The demo's cleanup deletes a member's bookings and then the member in **one** transaction. If the DAO committed after each statement, a failure halfway would leave half the work done. `DatabaseTest.failureRollsBack` proves an insert followed by an exception leaves nothing behind.

### 2. The acting staff member is set inside the transaction

Audited tables (booking, plans, memberships, invoices) refuse changes unless `hub.set_actor(staff_id)` was called in the same transaction (R18). `Database.inTransactionAs(staffId, work)` makes that call first. The setting is **transaction-local**, so it disappears at commit or rollback. With a connection pool, the next user of the connection can never inherit someone else's identity.

The Java layer has **no audit code at all**. The database trigger records every insert, update and delete with old and new values, and nothing the application does can skip it. The demo prints the trail, and it is still there after the bookings are deleted.

### 3. Parameterised SQL only

Every SQL string is a `static final` constant. Values travel only through `?` placeholders and `setInt` / `setString` / `setObject`. Even the audit query's list of ids is **one** array parameter (`= ANY (?)`), not text joined into the SQL.

**Why.** With concatenation, input such as `' OR '1'='1` becomes part of the SQL and changes what it does (SQL injection). With placeholders the driver sends the SQL and the values separately, so a value can only ever be a value. `MemberDaoTest.inputCannotInjectSql` stores the name `Robert'); DROP TABLE hub.member; --` and searches for `' OR '1'='1`: the name is saved literally, the search finds nothing, and the table is intact.

### 4. try-with-resources for every JDBC object

Each `Connection`, `PreparedStatement` and `ResultSet` is opened in a `try (...)` header. Java closes them in reverse order on every path, including exceptions.

**Why.** A leaked statement or connection holds a server process and memory until the server limit (100 connections by default) is reached, and then the whole application stops connecting. Closing by hand in `finally` blocks is easy to get wrong. try-with-resources makes it automatic.

### 5. The database enforces the rules; Java translates its refusals

The DAO does **not** check "is this slot free?" before inserting. Two front-desk staff could both check, both see the slot free, and both insert. The exclusion constraint refuses the second insert inside the database, even under concurrency (shown with two concurrent sessions in Stage 4).

What Java adds is **translation**. `DataAccessException.translate` maps the five-character SQLSTATE codes to a `Reason` the application can act on, and keeps the constraint name and the original exception:

| SQLSTATE | Reason | Example in the demo or tests |
|---|---|---|
| 23505 | DUPLICATE | second member with the same email, in another case |
| 23P01 | OVERLAP | Room A 11:00-12:00 over a 10:00-12:00 booking |
| 23514, 23502, class 22 | INVALID_DATA | Saturday booking, 10:30 start, malformed email |
| 23503 | REFERENCE | deleting a member who has bookings; unknown room |
| HB001, HB002 | NO_ACTOR | booking with no staff member set; inactive staff |
| other HB0xx | BUSINESS_RULE | changing an issued invoice (covered by the SQL tests) |
| class 08, 28 | CONNECTION | wrong password |

The exception is unchecked, so callers aren't forced to catch `SQLException` everywhere. The reason and constraint name are still there for a user interface to say "that room is already booked", not "ERROR 23P01".

### 6. Small mapping details that avoid real bugs

| Detail | Why |
|---|---|
| `rs.getObject("company_id", Integer.class)`, not `getInt` | `getInt` turns NULL into 0, which would make a freelancer look like a member of company 0 |
| `setNull(i, Types.INTEGER)` for a missing company | passing the null through as a typed SQL NULL |
| `LocalDateTime` for booking times | the column is `timestamp` (local Accra time, no zone), so no time-zone conversion happens on the way in or out |
| `INSERT ... RETURNING` | the generated key, `created_at` and defaults come back in the same round trip |
| `update`, `cancel` and `delete` return `boolean` | "no such row" is a normal outcome (false), not an error |
| Email normalised to lower-case in `Member` | the database only accepts lower-case, so `Ama@X.com` and `ama@x.com` are one person (BR04) |
| `cancel` only acts `WHERE status = 'CONFIRMED'` | cancelling twice is a no-op that returns false, not a second audit event |

### 7. Cancel versus delete

`BookingDao.cancel` is the normal way to remove a booking. The row stays for disputes, the slot becomes free, and the hours stop counting as usage. `delete` exists for full CRUD and for rows entered by mistake. Even then, the audit trail keeps a copy of the deleted row and who deleted it. A member with bookings, memberships or invoices **cannot** be deleted (`ON DELETE RESTRICT`), because that would erase billing history.

## Verification

| Check | Result |
|---|---|
| `mvn clean test` | 28 tests, 0 failures, 0 errors |
| Real data after the tests | unchanged: 8 members, 45 bookings, 123 audit events (every test rolls back) |
| `mvn -q compile exec:java` | all seven demo sections completed; every refusal had the expected reason |
| Demo run a second time | identical behaviour (it cleans up its member and bookings) |
| SQL suites after two demo runs | 61 + 24 + 32 = 117 PASS |

### How the tests leave no trace

`RolledBackTest` gives each test one connection with auto-commit off. It creates a throw-away staff member, sets it as actor, runs the test, and **rolls back**. Everything the test did, audit events included, disappears. The tests can run any number of times against the real database without changing it.

`DatabaseTest` is the exception: it has to prove that commits work. It only touches members, which are not audited, and deletes what it committed in a `finally` block.

Identity values (`member_id`, `booking_id`) skip numbers after the tests, because PostgreSQL never rolls back a sequence. Two transactions can then never receive the same number, and gaps are harmless.

### What the demo keeps, on purpose

After the demo, the business data is exactly as before. Two things remain:

- the **Front Desk (demo)** staff account, the identity the demo acts as;
- **6 audit events per run**, recording that the demo's bookings were created, changed, cancelled and deleted, and by whom.

The audit table is append-only (Stage 4), so this is the system working as designed. To fix R22 for real use, the reconciliation check is now limited to the imported bookings (`legacy_booking_id IS NOT NULL`). Previously it would have failed as soon as staff created a booking.

## Limitations (stated honestly)

- **No connection pool.** `DriverManager` opens a new physical connection per transaction. That's fine for a demo and tests, but a service would put a pool (such as HikariCP) behind `Database.getConnection()`. No DAO would change.
- **The password is in a properties file** for this local lab. A deployment would supply it through `HUB_DB_PASSWORD` or a secrets store.
- **Staff identity is a parameter.** A real application would take it from the logged-in user.
- **No validation duplicated in Java** apart from email normalisation. The database is the single source of truth for the rules. A user interface would add friendly checks before submitting, as a convenience, not as the enforcement.
