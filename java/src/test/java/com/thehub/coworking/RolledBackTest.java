package com.thehub.coworking;

import com.thehub.coworking.db.Database;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;

/**
 * Base class for integration tests against the real hub_coworking database.
 *
 * <p>Each test gets one connection with one open transaction, which is ROLLED BACK
 * afterwards. Tests can create, change and delete freely; nothing they do is kept,
 * not even the audit events, so the real data is never touched and the tests can run
 * any number of times. Inside the transaction a throw-away active staff member is
 * created and set as the actor, as the audit rules require.
 */
public abstract class RolledBackTest {

    protected static final Database DB = Database.fromConfig();

    /** A Monday far from the real data, so test bookings never meet imported ones. */
    protected static final LocalDate TEST_MONDAY = LocalDate.of(2030, 1, 7);

    protected Connection conn;
    protected int staffId;

    @BeforeEach
    void openTransaction() throws SQLException {
        conn = DB.getConnection();
        conn.setAutoCommit(false);
        staffId = createStaff(conn, "Test Staff", "test.staff@hub.test");
        Database.setActor(conn, staffId);
    }

    @AfterEach
    void rollBack() throws SQLException {
        if (conn != null) {
            conn.rollback();
            conn.close();
        }
    }

    protected static int createStaff(Connection c, String name, String email) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement(
                "INSERT INTO hub.staff (full_name, email) VALUES (?, ?) RETURNING staff_id")) {
            ps.setString(1, name);
            ps.setString(2, email);
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return rs.getInt(1);
            }
        }
    }

    protected static int resourceId(Connection c, String name) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("SELECT resource_id FROM hub.resource WHERE name = ?")) {
            ps.setString(1, name);
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return rs.getInt(1);
            }
        }
    }

    protected static LocalDateTime at(LocalDate day, int hour) {
        return LocalDateTime.of(day, LocalTime.of(hour, 0));
    }
}
