package com.thehub.coworking.dao;

import com.thehub.coworking.db.DataAccessException;
import com.thehub.coworking.model.Member;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Types;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Optional;

/**
 * Data access for members: create, read, update and delete rows in hub.member.
 *
 * <p>Rules every method follows:
 * <ul>
 *   <li>SQL text is a constant. Values are passed only through {@code ?} placeholders and
 *       {@code setXxx} calls, never joined into the SQL string, so input can never change
 *       what the SQL does (no SQL injection).</li>
 *   <li>Every PreparedStatement and ResultSet is opened in try-with-resources, so it is
 *       closed even when an exception is thrown.</li>
 *   <li>The Connection belongs to the caller, who controls the transaction.</li>
 *   <li>SQLException is translated into {@link DataAccessException} with a business reason.</li>
 * </ul>
 */
public class MemberDao {

    private static final String COLUMNS =
            "member_id, company_id, full_name, email, invoice_to_company, created_at";

    private static final String INSERT_SQL =
            "INSERT INTO hub.member (company_id, full_name, email, invoice_to_company) "
            + "VALUES (?, ?, ?, ?) RETURNING " + COLUMNS;

    private static final String SELECT_BY_ID_SQL =
            "SELECT " + COLUMNS + " FROM hub.member WHERE member_id = ?";

    private static final String SELECT_BY_EMAIL_SQL =
            "SELECT " + COLUMNS + " FROM hub.member WHERE email = ?";

    private static final String SELECT_ALL_SQL =
            "SELECT " + COLUMNS + " FROM hub.member ORDER BY full_name, member_id";

    private static final String UPDATE_SQL =
            "UPDATE hub.member SET company_id = ?, full_name = ?, email = ?, invoice_to_company = ? "
            + "WHERE member_id = ?";

    private static final String DELETE_SQL =
            "DELETE FROM hub.member WHERE member_id = ?";

    /** CREATE: inserts the member and returns it with the key and timestamp the database generated. */
    public Member create(Connection connection, Member member) {
        try (PreparedStatement ps = connection.prepareStatement(INSERT_SQL)) {
            setNullableInt(ps, 1, member.companyId());
            ps.setString(2, member.fullName());
            ps.setString(3, member.email());
            ps.setBoolean(4, member.invoiceToCompany());
            // RETURNING sends the inserted row back, so no second query is needed
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return map(rs);
            }
        } catch (SQLException e) {
            throw DataAccessException.translate("create member " + member.email(), e);
        }
    }

    /** READ one by key. Optional.empty() when there is no such member. */
    public Optional<Member> findById(Connection connection, int memberId) {
        try (PreparedStatement ps = connection.prepareStatement(SELECT_BY_ID_SQL)) {
            ps.setInt(1, memberId);
            return single(ps);
        } catch (SQLException e) {
            throw DataAccessException.translate("read member " + memberId, e);
        }
    }

    /** READ one by email, ignoring upper/lower case. */
    public Optional<Member> findByEmail(Connection connection, String email) {
        try (PreparedStatement ps = connection.prepareStatement(SELECT_BY_EMAIL_SQL)) {
            ps.setString(1, email.trim().toLowerCase(Locale.ROOT));
            return single(ps);
        } catch (SQLException e) {
            throw DataAccessException.translate("read member by email", e);
        }
    }

    /** READ all, ordered by name. */
    public List<Member> findAll(Connection connection) {
        try (PreparedStatement ps = connection.prepareStatement(SELECT_ALL_SQL);
             ResultSet rs = ps.executeQuery()) {
            List<Member> members = new ArrayList<>();
            while (rs.next()) {
                members.add(map(rs));
            }
            return members;
        } catch (SQLException e) {
            throw DataAccessException.translate("list members", e);
        }
    }

    /**
     * UPDATE: saves the member's name, email and company details.
     *
     * @return true if the member existed and was updated, false if there is no such member
     */
    public boolean update(Connection connection, Member member) {
        if (member.memberId() == null) {
            throw new IllegalArgumentException("Cannot update a member that has not been saved");
        }
        try (PreparedStatement ps = connection.prepareStatement(UPDATE_SQL)) {
            setNullableInt(ps, 1, member.companyId());
            ps.setString(2, member.fullName());
            ps.setString(3, member.email());
            ps.setBoolean(4, member.invoiceToCompany());
            ps.setInt(5, member.memberId());
            return ps.executeUpdate() == 1;
        } catch (SQLException e) {
            throw DataAccessException.translate("update member " + member.memberId(), e);
        }
    }

    /**
     * DELETE: removes a member. The database refuses (reason REFERENCE) if the member has
     * bookings, memberships or invoices: that history must be kept (ON DELETE RESTRICT).
     * Only a member created by mistake, with no history, can be deleted; their notes go
     * with them (ON DELETE CASCADE).
     *
     * @return true if a member was deleted, false if there was no such member
     */
    public boolean delete(Connection connection, int memberId) {
        try (PreparedStatement ps = connection.prepareStatement(DELETE_SQL)) {
            ps.setInt(1, memberId);
            return ps.executeUpdate() == 1;
        } catch (SQLException e) {
            throw DataAccessException.translate("delete member " + memberId, e);
        }
    }

    // ---------------------------------------------------------------- helpers

    private static Optional<Member> single(PreparedStatement ps) throws SQLException {
        try (ResultSet rs = ps.executeQuery()) {
            return rs.next() ? Optional.of(map(rs)) : Optional.empty();
        }
    }

    /** Turns the current ResultSet row into a Member. */
    private static Member map(ResultSet rs) throws SQLException {
        return new Member(
                rs.getInt("member_id"),
                rs.getObject("company_id", Integer.class),        // null stays null (getInt would give 0)
                rs.getString("full_name"),
                rs.getString("email"),
                rs.getBoolean("invoice_to_company"),
                rs.getObject("created_at", OffsetDateTime.class));
    }

    private static void setNullableInt(PreparedStatement ps, int index, Integer value) throws SQLException {
        if (value == null) {
            ps.setNull(index, Types.INTEGER);
        } else {
            ps.setInt(index, value);
        }
    }
}
