package com.thehub.coworking.db;

import java.sql.SQLException;
import org.postgresql.util.PSQLException;
import org.postgresql.util.ServerErrorMessage;

/**
 * An unchecked exception for every database failure, with the business reason attached.
 *
 * <p>JDBC reports every problem as a checked {@link SQLException} with a five-character
 * SQLSTATE code. Callers should not have to know those codes. This class translates them
 * once, in one place, into a {@link Reason} that means something to the application,
 * and keeps the original exception as the cause so nothing is lost for debugging.
 */
public class DataAccessException extends RuntimeException {

    /** What kind of problem the database reported. */
    public enum Reason {
        /** A unique value is already taken (SQLSTATE 23505), e.g. a member email. */
        DUPLICATE,
        /** An exclusion constraint refused an overlap (23P01), e.g. a double booking. */
        OVERLAP,
        /** A CHECK or NOT NULL rule failed, or a value had the wrong format (23514, 23502, class 22). */
        INVALID_DATA,
        /** A foreign key failed (23503): a referenced row is missing, or a row is still in use. */
        REFERENCE,
        /** No acting staff member, or an inactive one, for an audited change (HB001, HB002). */
        NO_ACTOR,
        /** Another business rule enforced by a trigger, e.g. a locked invoice (HB0xx). */
        BUSINESS_RULE,
        /** The database could not be reached or refused the login (class 08, 28). */
        CONNECTION,
        /** Anything else. */
        OTHER
    }

    private final Reason reason;
    private final String sqlState;
    private final String constraint;

    public DataAccessException(Reason reason, String message, String sqlState, String constraint, Throwable cause) {
        super(message, cause);
        this.reason = reason;
        this.sqlState = sqlState;
        this.constraint = constraint;
    }

    public Reason reason() {
        return reason;
    }

    /** The SQLSTATE code PostgreSQL returned, e.g. "23P01". */
    public String sqlState() {
        return sqlState;
    }

    /** The name of the constraint that refused the change, if PostgreSQL reported one. */
    public String constraint() {
        return constraint;
    }

    /**
     * Translates a SQLException into a DataAccessException.
     *
     * @param action what the application was trying to do, in plain words, for the message
     */
    public static DataAccessException translate(String action, SQLException e) {
        String state = e.getSQLState() == null ? "" : e.getSQLState();
        String constraint = constraintName(e);
        Reason reason = reasonFor(state);
        String message = "Could not " + action + ": " + explain(reason)
                + (constraint != null ? " [constraint " + constraint + "]" : "")
                + " (SQLSTATE " + state + ": " + firstLine(e.getMessage()) + ")";
        return new DataAccessException(reason, message, state, constraint, e);
    }

    private static Reason reasonFor(String state) {
        return switch (state) {
            case "23505" -> Reason.DUPLICATE;
            case "23P01" -> Reason.OVERLAP;
            case "23514", "23502" -> Reason.INVALID_DATA;
            case "23503" -> Reason.REFERENCE;
            case "HB001", "HB002" -> Reason.NO_ACTOR;
            default -> {
                if (state.startsWith("HB")) yield Reason.BUSINESS_RULE;
                if (state.startsWith("22")) yield Reason.INVALID_DATA;
                if (state.startsWith("08") || state.startsWith("28")) yield Reason.CONNECTION;
                yield Reason.OTHER;
            }
        };
    }

    private static String explain(Reason reason) {
        return switch (reason) {
            case DUPLICATE -> "that value is already in use";
            case OVERLAP -> "it overlaps an existing record for the same time";
            case INVALID_DATA -> "the data breaks a validation rule";
            case REFERENCE -> "it refers to a record that does not exist, or the record is still in use";
            case NO_ACTOR -> "no active staff member is recorded as making this change";
            case BUSINESS_RULE -> "a business rule does not allow it";
            case CONNECTION -> "the database could not be reached or refused the login";
            case OTHER -> "the database reported an error";
        };
    }

    /** PostgreSQL's driver reports the constraint name; plain JDBC has no standard way to get it. */
    private static String constraintName(SQLException e) {
        if (e instanceof PSQLException psql) {
            ServerErrorMessage server = psql.getServerErrorMessage();
            if (server != null) {
                return server.getConstraint();
            }
        }
        return null;
    }

    private static String firstLine(String text) {
        if (text == null) {
            return "";
        }
        int newline = text.indexOf('\n');
        return newline < 0 ? text : text.substring(0, newline);
    }
}
