package com.thehub.coworking.demo;

import com.thehub.coworking.dao.BookingDao;
import com.thehub.coworking.dao.MemberDao;
import com.thehub.coworking.db.DataAccessException;
import com.thehub.coworking.db.Database;
import com.thehub.coworking.model.Booking;
import com.thehub.coworking.model.Member;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.DayOfWeek;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.temporal.TemporalAdjusters;
import java.util.List;

/**
 * Runnable demo of the data-access layer against the real hub_coworking database.
 *
 * <p>Walks through create, read, update and delete for members and bookings, and shows
 * the database refusing a duplicate email, a double booking, a weekend booking, a change
 * with no acting staff member, and the deletion of a member who has history.
 *
 * <p>It cleans up after itself: the demo member and bookings are deleted at the end, so
 * the business answers and reconciliation checks are unaffected. Two things are kept on
 * purpose: the "Front Desk (demo)" staff account, and the audit events, which are
 * append-only and record that the demo's bookings existed and who removed them.
 *
 * <p>Run: {@code mvn -q compile exec:java} from the java folder.
 */
public final class HubDemo {

    private static final String DEMO_STAFF_EMAIL = "frontdesk.demo@thehub.test";
    private static final String DEMO_MEMBER_EMAIL = "ama.demo@example.com";

    private final Database db = Database.fromConfig();
    private final MemberDao members = new MemberDao();
    private final BookingDao bookings = new BookingDao();

    public static void main(String[] args) {
        try {
            new HubDemo().run();
        } catch (DataAccessException e) {
            System.err.println();
            System.err.println("DEMO STOPPED: " + e.getMessage());
            System.err.println("Is the labdb container running and published on port 5433? (docker ps)");
            System.exit(1);
        }
    }

    private void run() {
        heading("0. Connection");
        System.out.println("URL      : " + db.url());
        System.out.println("Server   : " + db.inTransaction(c -> text(c, "SELECT current_database() || ', ' || version()")));

        int staffId = db.inTransaction(HubDemo::findOrCreateDemoStaff);
        System.out.println("Acting as: Front Desk (demo), staff_id " + staffId);

        // A leftover from an interrupted earlier run would make the demo's own inserts clash.
        removeDemoData(staffId, false);

        LocalDate day = nextWeekMonday();
        int roomA = db.inTransaction(c -> resourceId(c, "Room A"));
        int roomB = db.inTransaction(c -> resourceId(c, "Room B"));

        // ------------------------------------------------------------------ members
        heading("1. Member: CREATE");
        Member ama = db.inTransaction(c ->
                members.create(c, Member.unsaved("Ama Demo", "Ama.Demo@Example.com", null, false)));
        System.out.println("Created  : " + ama);
        System.out.println("           (email typed as Ama.Demo@Example.com, stored lower-case)");

        heading("2. Member: READ");
        System.out.println("By id    : " + db.inTransaction(c -> members.findById(c, ama.memberId())).orElseThrow().fullName());
        System.out.println("By email : " + db.inTransaction(c -> members.findByEmail(c, "AMA.DEMO@EXAMPLE.COM")).orElseThrow().fullName()
                + "   (searched in upper case)");
        List<Member> all = db.inTransaction(members::findAll);
        System.out.println("All      : " + all.size() + " members: "
                + String.join(", ", all.stream().map(Member::fullName).toList()));
        System.out.println("Injection: findByEmail(\"' OR '1'='1\") found "
                + (db.inTransaction(c -> members.findByEmail(c, "' OR '1'='1")).isPresent() ? "a member (BAD)" : "nothing (input is data, not SQL)"));

        heading("3. Member: UPDATE");
        Member renamed = ama.withFullName("Ama Mensah");
        System.out.println("Updated  : " + db.inTransaction(c -> members.update(c, renamed)));
        System.out.println("Now      : " + db.inTransaction(c -> members.findById(c, ama.memberId())).orElseThrow().fullName());

        attempt("Refused  : a second member with the same email (different case)", () -> db.inTransaction(c ->
                members.create(c, Member.unsaved("Someone Else", "AMA.DEMO@example.com", null, false))));

        // ------------------------------------------------------------------ bookings
        heading("4. Booking: CREATE (" + day + ", a Monday)");
        Booking meeting = db.inTransactionAs(staffId, c ->
                bookings.create(c, Booking.unsaved(ama.memberId(), roomA, at(day, 10), at(day, 12))));
        System.out.println("Created  : booking " + meeting.bookingId() + ", Room A " + meeting.startsAt().toLocalTime()
                + "-" + meeting.endsAt().toLocalTime() + " (" + meeting.hours() + " hours), " + meeting.status());

        attempt("Refused  : Room A 11:00-12:00, overlapping it", () -> db.inTransactionAs(staffId, c ->
                bookings.create(c, Booking.unsaved(ama.memberId(), roomA, at(day, 11), at(day, 12)))));
        LocalDate saturday = day.minusDays(2);
        attempt("Refused  : Room A on Saturday " + saturday, () -> db.inTransactionAs(staffId, c ->
                bookings.create(c, Booking.unsaved(ama.memberId(), roomA, at(saturday, 10), at(saturday, 11)))));
        attempt("Refused  : a booking made with no acting staff member", () -> db.inTransaction(c ->
                bookings.create(c, Booking.unsaved(ama.memberId(), roomB, at(day, 9), at(day, 10)))));

        heading("5. Booking: UPDATE (reschedule, then cancel)");
        Booking moved = meeting.rescheduled(roomB, at(day, 14), at(day, 16));
        System.out.println("Moved    : " + db.inTransactionAs(staffId, c -> bookings.update(c, moved))
                + ", booking " + meeting.bookingId() + " is now Room B 14:00-16:00");

        Booking quickCall = db.inTransactionAs(staffId, c ->
                bookings.create(c, Booking.unsaved(ama.memberId(), roomA, at(day, 10), at(day, 11))));
        System.out.println("Created  : booking " + quickCall.bookingId() + ", Room A 10:00-11:00 (free again after the move)");
        System.out.println("Cancelled: " + db.inTransactionAs(staffId, c -> bookings.cancel(c, quickCall.bookingId()))
                + ", booking " + quickCall.bookingId());

        System.out.println("Ama's bookings:");
        db.inTransaction(c -> bookings.findByMember(c, ama.memberId())).forEach(b -> System.out.printf(
                "           #%-4d %s %s-%s  %-9s%n", b.bookingId(), b.startsAt().toLocalDate(),
                b.startsAt().toLocalTime(), b.endsAt().toLocalTime(), b.status()));

        // ------------------------------------------------------------------ delete
        heading("6. DELETE");
        attempt("Refused  : deleting Ama while she has bookings (their history must be kept)", () ->
                db.inTransactionAs(staffId, c -> members.delete(c, ama.memberId())));

        removeDemoData(staffId, true);

        heading("7. Audit trail of the demo bookings (kept after deletion; append-only)");
        db.inTransaction(c -> {
            printAuditTrail(c, List.of(meeting.bookingId(), quickCall.bookingId()));
            return null;
        });

        heading("Demo complete");
    }

    /** Deletes the demo member and any bookings, in one transaction: all or nothing. */
    private void removeDemoData(int staffId, boolean verbose) {
        db.inTransactionAs(staffId, c -> {
            members.findByEmail(c, DEMO_MEMBER_EMAIL).ifPresent(m -> {
                List<Booking> theirs = bookings.findByMember(c, m.memberId());
                theirs.forEach(b -> bookings.delete(c, b.bookingId()));
                members.delete(c, m.memberId());
                if (verbose) {
                    System.out.println("Deleted  : " + theirs.size() + " demo bookings, then member " + m.fullName()
                            + " (no history left, so the delete is allowed)");
                } else {
                    System.out.println("Cleanup  : removed leftovers of an interrupted earlier run");
                }
            });
            return null;
        });
    }

    // ---------------------------------------------------------------- helpers

    private static void attempt(String label, Runnable action) {
        try {
            action.run();
            System.out.println(label + "\n           !! the database ACCEPTED it (unexpected)");
        } catch (DataAccessException e) {
            System.out.println(label + "\n           -> " + e.reason() + ": " + e.getMessage());
        }
    }

    /**
     * The demo needs an active staff member to act as. A real system would use the
     * logged-in user. Staff are not audited, so no actor is needed to create one.
     */
    private static int findOrCreateDemoStaff(Connection c) {
        try (PreparedStatement insert = c.prepareStatement(
                     "INSERT INTO hub.staff (full_name, email) VALUES ('Front Desk (demo)', ?) "
                     + "ON CONFLICT (email) DO NOTHING");
             PreparedStatement select = c.prepareStatement(
                     "SELECT staff_id FROM hub.staff WHERE email = ? AND is_active")) {
            insert.setString(1, DEMO_STAFF_EMAIL);
            insert.executeUpdate();
            select.setString(1, DEMO_STAFF_EMAIL);
            try (ResultSet rs = select.executeQuery()) {
                if (!rs.next()) {
                    throw new IllegalStateException("The demo staff account exists but is inactive");
                }
                return rs.getInt(1);
            }
        } catch (SQLException e) {
            throw DataAccessException.translate("find or create the demo staff account", e);
        }
    }

    private static int resourceId(Connection c, String name) {
        try (PreparedStatement ps = c.prepareStatement("SELECT resource_id FROM hub.resource WHERE name = ?")) {
            ps.setString(1, name);
            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    throw new IllegalStateException("No resource named " + name);
                }
                return rs.getInt(1);
            }
        } catch (SQLException e) {
            throw DataAccessException.translate("look up resource " + name, e);
        }
    }

    private static void printAuditTrail(Connection c, List<Integer> bookingIds) {
        String sql = "SELECT a.record_key, a.action, s.full_name, a.changed_at, "
                + "       coalesce(a.new_values, a.old_values) ->> 'status' AS status "
                + "FROM hub.audit_event a JOIN hub.staff s USING (staff_id) "
                + "WHERE a.table_name = 'booking' AND a.record_key = ANY (?) "
                + "ORDER BY a.audit_event_id";
        try (PreparedStatement ps = c.prepareStatement(sql)) {
            // the whole list is ONE parameter (a text array), still no string concatenation
            ps.setArray(1, c.createArrayOf("text", bookingIds.stream().map(String::valueOf).toArray()));
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    System.out.printf("           booking %-4s %-6s status %-9s by %s at %s%n",
                            rs.getString("record_key"), rs.getString("action"), rs.getString("status"),
                            rs.getString("full_name"), rs.getObject("changed_at", java.time.OffsetDateTime.class)
                                    .toLocalDateTime().withNano(0));
                }
            }
        } catch (SQLException e) {
            throw DataAccessException.translate("read the audit trail", e);
        }
    }

    private static String text(Connection c, String sql) {
        try (PreparedStatement ps = c.prepareStatement(sql); ResultSet rs = ps.executeQuery()) {
            rs.next();
            String value = rs.getString(1);
            return value.length() > 60 ? value.substring(0, 60) + "..." : value;
        } catch (SQLException e) {
            throw DataAccessException.translate("run " + sql, e);
        }
    }

    private static LocalDate nextWeekMonday() {
        return LocalDate.now().plusDays(7).with(TemporalAdjusters.nextOrSame(DayOfWeek.MONDAY));
    }

    private static LocalDateTime at(LocalDate day, int hour) {
        return LocalDateTime.of(day, LocalTime.of(hour, 0));
    }

    private static void heading(String title) {
        System.out.println();
        System.out.println("=== " + title + " " + "=".repeat(Math.max(3, 70 - title.length())));
    }
}
