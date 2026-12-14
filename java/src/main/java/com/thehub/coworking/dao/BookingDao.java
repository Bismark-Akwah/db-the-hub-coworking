package com.thehub.coworking.dao;

import com.thehub.coworking.db.DataAccessException;
import com.thehub.coworking.model.Booking;
import com.thehub.coworking.model.BookingStatus;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * Data access for bookings: create, read, update and delete rows in hub.booking.
 *
 * <p>Two things are deliberately NOT done here, because the database does them better:
 * <ul>
 *   <li><b>No "is the slot free?" check before inserting.</b> Two staff booking at the same
 *       moment would both see the slot free and both insert. The exclusion constraint
 *       booking_no_double_booking refuses the second one inside the database, even under
 *       concurrency. A refusal arrives as DataAccessException with reason OVERLAP.</li>
 *   <li><b>No audit code.</b> Every insert, update and delete is recorded by a database
 *       trigger. The caller must therefore run these methods in a transaction with an
 *       acting staff member ({@code Database.inTransactionAs}); otherwise the change is
 *       refused with reason NO_ACTOR.</li>
 * </ul>
 */
public class BookingDao {

    private static final String COLUMNS =
            "booking_id, member_id, resource_id, starts_at, ends_at, status, created_at, cancelled_at, legacy_booking_id";

    private static final String INSERT_SQL =
            "INSERT INTO hub.booking (member_id, resource_id, starts_at, ends_at) "
            + "VALUES (?, ?, ?, ?) RETURNING " + COLUMNS;

    private static final String SELECT_BY_ID_SQL =
            "SELECT " + COLUMNS + " FROM hub.booking WHERE booking_id = ?";

    private static final String SELECT_BY_MEMBER_SQL =
            "SELECT " + COLUMNS + " FROM hub.booking WHERE member_id = ? ORDER BY starts_at, booking_id";

    private static final String UPDATE_SQL =
            "UPDATE hub.booking SET resource_id = ?, starts_at = ?, ends_at = ? WHERE booking_id = ?";

    private static final String CANCEL_SQL =
            "UPDATE hub.booking SET status = 'CANCELLED', cancelled_at = now() "
            + "WHERE booking_id = ? AND status = 'CONFIRMED'";

    private static final String DELETE_SQL =
            "DELETE FROM hub.booking WHERE booking_id = ?";

    /** CREATE: books a resource. Returns the saved booking with its generated key. */
    public Booking create(Connection connection, Booking booking) {
        try (PreparedStatement ps = connection.prepareStatement(INSERT_SQL)) {
            ps.setInt(1, booking.memberId());
            ps.setInt(2, booking.resourceId());
            // LocalDateTime maps to PostgreSQL "timestamp" (no time zone): no conversion happens
            ps.setObject(3, booking.startsAt());
            ps.setObject(4, booking.endsAt());
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return map(rs);
            }
        } catch (SQLException e) {
            throw DataAccessException.translate(
                    "book resource " + booking.resourceId() + " from " + booking.startsAt() + " to " + booking.endsAt(), e);
        }
    }

    /** READ one by key. */
    public Optional<Booking> findById(Connection connection, int bookingId) {
        try (PreparedStatement ps = connection.prepareStatement(SELECT_BY_ID_SQL)) {
            ps.setInt(1, bookingId);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? Optional.of(map(rs)) : Optional.empty();
            }
        } catch (SQLException e) {
            throw DataAccessException.translate("read booking " + bookingId, e);
        }
    }

    /** READ all bookings of one member, confirmed and cancelled, in time order. */
    public List<Booking> findByMember(Connection connection, int memberId) {
        try (PreparedStatement ps = connection.prepareStatement(SELECT_BY_MEMBER_SQL)) {
            ps.setInt(1, memberId);
            try (ResultSet rs = ps.executeQuery()) {
                List<Booking> bookings = new ArrayList<>();
                while (rs.next()) {
                    bookings.add(map(rs));
                }
                return bookings;
            }
        } catch (SQLException e) {
            throw DataAccessException.translate("list bookings of member " + memberId, e);
        }
    }

    /**
     * UPDATE: moves a booking to another resource and/or time. The member does not change:
     * giving a booking to someone else is a cancellation plus a new booking.
     * The same constraints apply as for a new booking (no overlap, opening hours).
     *
     * @return true if the booking existed and was updated
     */
    public boolean update(Connection connection, Booking booking) {
        if (booking.bookingId() == null) {
            throw new IllegalArgumentException("Cannot update a booking that has not been saved");
        }
        try (PreparedStatement ps = connection.prepareStatement(UPDATE_SQL)) {
            ps.setInt(1, booking.resourceId());
            ps.setObject(2, booking.startsAt());
            ps.setObject(3, booking.endsAt());
            ps.setInt(4, booking.bookingId());
            return ps.executeUpdate() == 1;
        } catch (SQLException e) {
            throw DataAccessException.translate("reschedule booking " + booking.bookingId(), e);
        }
    }

    /**
     * UPDATE (status): cancels a confirmed booking. This is the normal way to remove a
     * booking: the record stays for disputes, the slot becomes free, and the hours no
     * longer count as usage.
     *
     * @return true if a confirmed booking was cancelled, false if not found or already cancelled
     */
    public boolean cancel(Connection connection, int bookingId) {
        try (PreparedStatement ps = connection.prepareStatement(CANCEL_SQL)) {
            ps.setInt(1, bookingId);
            return ps.executeUpdate() == 1;
        } catch (SQLException e) {
            throw DataAccessException.translate("cancel booking " + bookingId, e);
        }
    }

    /**
     * DELETE: removes a booking row entirely. Meant for a booking entered by mistake;
     * a real booking a member no longer wants should be {@link #cancel cancelled}.
     * The audit trail keeps a copy of the deleted row and who deleted it.
     *
     * @return true if a booking was deleted
     */
    public boolean delete(Connection connection, int bookingId) {
        try (PreparedStatement ps = connection.prepareStatement(DELETE_SQL)) {
            ps.setInt(1, bookingId);
            return ps.executeUpdate() == 1;
        } catch (SQLException e) {
            throw DataAccessException.translate("delete booking " + bookingId, e);
        }
    }

    private static Booking map(ResultSet rs) throws SQLException {
        return new Booking(
                rs.getInt("booking_id"),
                rs.getInt("member_id"),
                rs.getInt("resource_id"),
                rs.getObject("starts_at", LocalDateTime.class),
                rs.getObject("ends_at", LocalDateTime.class),
                BookingStatus.valueOf(rs.getString("status")),
                rs.getObject("created_at", OffsetDateTime.class),
                rs.getObject("cancelled_at", OffsetDateTime.class),
                rs.getObject("legacy_booking_id", Integer.class));
    }
}
