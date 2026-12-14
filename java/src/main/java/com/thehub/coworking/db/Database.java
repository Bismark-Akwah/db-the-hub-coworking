package com.thehub.coworking.db;

import java.io.IOException;
import java.io.InputStream;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.util.Properties;
import java.util.function.Function;

/**
 * Opens connections to the hub_coworking database and runs units of work in transactions.
 *
 * <p>The DAOs never open, commit or close connections themselves. They receive a
 * {@link Connection} from the caller, so the caller decides what belongs in one
 * transaction (for example, closing one membership and opening the next must succeed
 * or fail together).
 *
 * <p>Connections come from {@link DriverManager}: a new physical connection each time.
 * That is fine for a demo and tests. A production service would use a connection pool
 * (such as HikariCP) behind the same {@link #getConnection()} method.
 */
public final class Database {

    private final String url;
    private final String user;
    private final String password;

    public Database(String url, String user, String password) {
        this.url = url;
        this.user = user;
        this.password = password;
    }

    /**
     * Reads database.properties from the classpath. Each value can be overridden by an
     * environment variable (HUB_DB_URL, HUB_DB_USER, HUB_DB_PASSWORD).
     */
    public static Database fromConfig() {
        Properties props = new Properties();
        try (InputStream in = Database.class.getResourceAsStream("/database.properties")) {
            if (in == null) {
                throw new IllegalStateException("database.properties not found on the classpath");
            }
            props.load(in);
        } catch (IOException e) {
            throw new IllegalStateException("Could not read database.properties", e);
        }
        return new Database(
                setting("HUB_DB_URL", props.getProperty("db.url")),
                setting("HUB_DB_USER", props.getProperty("db.user")),
                setting("HUB_DB_PASSWORD", props.getProperty("db.password")));
    }

    private static String setting(String envName, String fileValue) {
        String fromEnv = System.getenv(envName);
        return (fromEnv != null && !fromEnv.isBlank()) ? fromEnv : fileValue;
    }

    public String url() {
        return url;
    }

    /** Opens a new connection. The caller must close it (use try-with-resources). */
    public Connection getConnection() throws SQLException {
        return DriverManager.getConnection(url, user, password);
    }

    /**
     * Records which staff member is acting, for the rest of the current transaction.
     * The database's audit triggers refuse changes to audited tables (bookings, prices,
     * memberships, invoices) when no actor is set. The value is transaction-local
     * (set_config(..., true) inside hub.set_actor), so it disappears at commit or
     * rollback and cannot leak to whoever uses this connection next.
     */
    public static void setActor(Connection connection, int staffId) {
        try (PreparedStatement ps = connection.prepareStatement("SELECT hub.set_actor(?)")) {
            ps.setInt(1, staffId);
            ps.execute();
        } catch (SQLException e) {
            throw DataAccessException.translate("set the acting staff member", e);
        }
    }

    /** Runs work in one transaction with no acting staff member (for non-audited tables). */
    public <T> T inTransaction(Function<Connection, T> work) {
        return run(null, work);
    }

    /** Runs work in one transaction on behalf of a staff member (required for audited tables). */
    public <T> T inTransactionAs(int staffId, Function<Connection, T> work) {
        return run(staffId, work);
    }

    /**
     * Opens a connection, starts a transaction, runs the work, then commits.
     * If anything fails, the transaction is rolled back and the error is rethrown,
     * so the database never keeps half of a unit of work.
     * try-with-resources closes the connection on every path, including exceptions.
     */
    private <T> T run(Integer staffId, Function<Connection, T> work) {
        try (Connection connection = getConnection()) {
            connection.setAutoCommit(false);
            try {
                if (staffId != null) {
                    setActor(connection, staffId);
                }
                T result = work.apply(connection);
                connection.commit();
                return result;
            } catch (RuntimeException e) {
                rollbackQuietly(connection, e);
                throw e;
            }
        } catch (SQLException e) {
            throw DataAccessException.translate("open, commit or close a database transaction", e);
        }
    }

    private static void rollbackQuietly(Connection connection, RuntimeException original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            // Keep the original error as the main one; record the rollback failure with it.
            original.addSuppressed(rollbackFailure);
        }
    }
}
