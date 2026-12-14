package com.thehub.coworking.dao;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.thehub.coworking.RolledBackTest;
import com.thehub.coworking.db.DataAccessException;
import com.thehub.coworking.db.DataAccessException.Reason;
import com.thehub.coworking.db.Database;
import com.thehub.coworking.model.Booking;
import com.thehub.coworking.model.BookingStatus;
import com.thehub.coworking.model.Member;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

class BookingDaoTest extends RolledBackTest {

    private final BookingDao bookings = new BookingDao();
    private int memberId;
    private int roomA;
    private int roomB;

    @BeforeEach
    void createMember() throws SQLException {
        memberId = new MemberDao().create(conn, Member.unsaved("Booking Tester", "booker@example.com", null, false))
                .memberId();
        roomA = resourceId(conn, "Room A");
        roomB = resourceId(conn, "Room B");
    }

    private Booking book(int resource, int fromHour, int toHour) {
        return bookings.create(conn, Booking.unsaved(memberId, resource, at(TEST_MONDAY, fromHour), at(TEST_MONDAY, toHour)));
    }

    private Reason refusal(Runnable action) {
        return assertThrows(DataAccessException.class, action::run).reason();
    }

    @Test
    @DisplayName("create returns a CONFIRMED booking with its key; a 2-hour booking is 2 hours")
    void createReturnsSavedBooking() {
        Booking saved = book(roomA, 10, 12);

        assertNotNull(saved.bookingId());
        assertEquals(BookingStatus.CONFIRMED, saved.status());
        assertEquals(at(TEST_MONDAY, 10), saved.startsAt());
        assertEquals(2, saved.hours());
        assertNull(saved.cancelledAt());
    }

    @Test
    @DisplayName("findById and findByMember read bookings back in time order")
    void readsBack() {
        Booking late = book(roomA, 15, 16);
        Booking early = book(roomB, 9, 10);

        assertEquals(late, bookings.findById(conn, late.bookingId()).orElseThrow());
        assertEquals(List.of(early, late), bookings.findByMember(conn, memberId));
        assertTrue(bookings.findById(conn, -1).isEmpty());
    }

    @Test
    @DisplayName("update moves a booking to another room and time")
    void updateReschedules() {
        Booking saved = book(roomA, 10, 11);

        assertTrue(bookings.update(conn, saved.rescheduled(roomB, at(TEST_MONDAY, 14), at(TEST_MONDAY, 16))));

        Booking reloaded = bookings.findById(conn, saved.bookingId()).orElseThrow();
        assertEquals(roomB, reloaded.resourceId());
        assertEquals(2, reloaded.hours());
    }

    @Test
    @DisplayName("back-to-back bookings (10-11, 11-12) do not overlap")
    void adjacentBookingsAllowed() {
        book(roomA, 10, 11);
        book(roomA, 11, 12);

        assertEquals(2, bookings.findByMember(conn, memberId).size());
    }

    @Test
    @DisplayName("a double booking is refused by the exclusion constraint: OVERLAP")
    void doubleBookingRefused() {
        book(roomA, 10, 12);

        DataAccessException e = assertThrows(DataAccessException.class, () -> book(roomA, 11, 12));

        assertEquals(Reason.OVERLAP, e.reason());
        assertEquals("booking_no_double_booking", e.constraint());
        assertTrue(e.getMessage().contains("overlaps an existing record"));
    }

    @Test
    @DisplayName("rescheduling into an occupied slot is refused too: OVERLAP")
    void rescheduleIntoOccupiedSlotRefused() {
        book(roomA, 10, 11);
        Booking other = book(roomB, 10, 11);

        assertEquals(Reason.OVERLAP,
                refusal(() -> bookings.update(conn, other.rescheduled(roomA, at(TEST_MONDAY, 10), at(TEST_MONDAY, 11)))));
    }

    @Test
    @DisplayName("cancel frees the slot for someone else; cancelling twice returns false")
    void cancelFreesTheSlot() {
        Booking first = book(roomA, 10, 11);

        assertTrue(bookings.cancel(conn, first.bookingId()));
        Booking cancelled = bookings.findById(conn, first.bookingId()).orElseThrow();
        assertEquals(BookingStatus.CANCELLED, cancelled.status());
        assertNotNull(cancelled.cancelledAt());

        assertNotNull(book(roomA, 10, 11).bookingId());       // the same slot is free again
        assertFalse(bookings.cancel(conn, first.bookingId()));
    }

    @Test
    @DisplayName("bookings outside Monday to Friday 09:00 to 17:00 are refused: INVALID_DATA")
    void openingHoursEnforced() {
        assertEquals(Reason.INVALID_DATA, refusal(() -> book(roomA, 8, 9)));
    }

    @Test
    @DisplayName("weekend bookings are refused")
    void weekendRefused() {
        DataAccessException e = assertThrows(DataAccessException.class, () -> bookings.create(conn,
                Booking.unsaved(memberId, roomA, at(TEST_MONDAY.minusDays(2), 10), at(TEST_MONDAY.minusDays(2), 11))));

        assertEquals("booking_within_opening_hours", e.constraint());
    }

    @Test
    @DisplayName("bookings must be whole hours")
    void wholeHoursEnforced() {
        DataAccessException e = assertThrows(DataAccessException.class, () -> bookings.create(conn,
                Booking.unsaved(memberId, roomA, at(TEST_MONDAY, 10).plusMinutes(30), at(TEST_MONDAY, 11))));

        assertEquals(Reason.INVALID_DATA, e.reason());
        assertEquals("booking_whole_hours", e.constraint());
    }

    @Test
    @DisplayName("booking a resource that does not exist is refused: REFERENCE")
    void unknownResourceRefused() {
        assertEquals(Reason.REFERENCE, refusal(() -> book(-1, 10, 11)));
    }

    @Test
    @DisplayName("delete removes the row, and the audit trail keeps who created and deleted it")
    void deleteIsAudited() throws SQLException {
        Booking saved = book(roomA, 10, 11);

        assertTrue(bookings.delete(conn, saved.bookingId()));
        assertTrue(bookings.findById(conn, saved.bookingId()).isEmpty());
        assertFalse(bookings.delete(conn, saved.bookingId()));

        assertEquals(List.of("INSERT by " + staffId, "DELETE by " + staffId), auditTrail(conn, saved.bookingId()));
    }

    @Test
    @DisplayName("without an acting staff member, a booking is refused: NO_ACTOR")
    void noActorRefused() throws SQLException {
        try (Connection noActor = DB.getConnection()) {
            noActor.setAutoCommit(false);
            try {
                DataAccessException e = assertThrows(DataAccessException.class, () -> bookings.create(noActor,
                        Booking.unsaved(memberIdVisibleElsewhere(noActor), roomA, at(TEST_MONDAY, 10), at(TEST_MONDAY, 11))));
                assertEquals(Reason.NO_ACTOR, e.reason());
                assertEquals("HB001", e.sqlState());
            } finally {
                noActor.rollback();
            }
        }
    }

    @Test
    @DisplayName("an inactive staff member cannot act: NO_ACTOR")
    void inactiveStaffRefused() throws SQLException {
        try (Connection other = DB.getConnection()) {
            other.setAutoCommit(false);
            try {
                // staff 1 is the migration account, deactivated after the import
                DataAccessException e = assertThrows(DataAccessException.class, () -> Database.setActor(other, 1));
                assertEquals(Reason.NO_ACTOR, e.reason());
                assertEquals("HB002", e.sqlState());
            } finally {
                other.rollback();
            }
        }
    }

    /** The test member is uncommitted, so another connection must use an existing member. */
    private static int memberIdVisibleElsewhere(Connection c) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("SELECT min(member_id) FROM hub.member");
             ResultSet rs = ps.executeQuery()) {
            rs.next();
            return rs.getInt(1);
        }
    }

    private static List<String> auditTrail(Connection c, int bookingId) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement(
                "SELECT action, staff_id FROM hub.audit_event "
                + "WHERE table_name = 'booking' AND record_key = ? ORDER BY audit_event_id")) {
            ps.setString(1, String.valueOf(bookingId));
            try (ResultSet rs = ps.executeQuery()) {
                List<String> trail = new ArrayList<>();
                while (rs.next()) {
                    trail.add(rs.getString("action") + " by " + rs.getInt("staff_id"));
                }
                return trail;
            }
        }
    }
}
