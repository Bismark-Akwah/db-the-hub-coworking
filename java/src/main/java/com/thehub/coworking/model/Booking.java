package com.thehub.coworking.model;

import java.time.Duration;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.util.Objects;

/**
 * A member's reservation of one resource for one or more whole hours (table hub.booking).
 *
 * <p>Times are {@link LocalDateTime}: local Accra wall-clock time, matching the
 * database column type {@code timestamp} (without time zone).
 *
 * @param bookingId        database key; null until saved
 * @param memberId         who booked
 * @param resourceId       which room or desk
 * @param startsAt         first hour booked (on the hour)
 * @param endsAt           end of the last hour booked (on the hour, exclusive)
 * @param status           CONFIRMED or CANCELLED
 * @param createdAt        set by the database
 * @param cancelledAt      set when cancelled, otherwise null
 * @param legacyBookingId  row id in bookings.csv for imported bookings, otherwise null
 */
public record Booking(Integer bookingId,
                      int memberId,
                      int resourceId,
                      LocalDateTime startsAt,
                      LocalDateTime endsAt,
                      BookingStatus status,
                      OffsetDateTime createdAt,
                      OffsetDateTime cancelledAt,
                      Integer legacyBookingId) {

    public Booking {
        Objects.requireNonNull(startsAt, "startsAt");
        Objects.requireNonNull(endsAt, "endsAt");
        Objects.requireNonNull(status, "status");
    }

    /** A new booking that has not been saved yet. */
    public static Booking unsaved(int memberId, int resourceId, LocalDateTime startsAt, LocalDateTime endsAt) {
        return new Booking(null, memberId, resourceId, startsAt, endsAt, BookingStatus.CONFIRMED, null, null, null);
    }

    /** The same booking moved to another resource or time. */
    public Booking rescheduled(int newResourceId, LocalDateTime newStartsAt, LocalDateTime newEndsAt) {
        return new Booking(bookingId, memberId, newResourceId, newStartsAt, newEndsAt, status,
                createdAt, cancelledAt, legacyBookingId);
    }

    public long hours() {
        return Duration.between(startsAt, endsAt).toHours();
    }
}
