package com.thehub.coworking.db;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.thehub.coworking.dao.MemberDao;
import com.thehub.coworking.model.Member;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

/**
 * Tests of Database.inTransaction itself. These use real commits, so each test
 * removes what it committed. Members are not audited, so nothing is left behind.
 */
class DatabaseTest {

    private static final Database DB = Database.fromConfig();
    private final MemberDao members = new MemberDao();

    @Test
    @DisplayName("connects to the hub_coworking database on port 5433")
    void connectsToTheRightDatabase() {
        assertTrue(DB.url().contains(":5433/hub_coworking"));
        String database = DB.inTransaction(c -> {
            try (var ps = c.prepareStatement("SELECT current_database()"); var rs = ps.executeQuery()) {
                rs.next();
                return rs.getString(1);
            } catch (java.sql.SQLException e) {
                throw DataAccessException.translate("read the database name", e);
            }
        });
        assertEquals("hub_coworking", database);
    }

    @Test
    @DisplayName("a failure inside a transaction rolls back everything done before it")
    void failureRollsBack() {
        String email = "rollback.check@example.com";

        IllegalStateException e = assertThrows(IllegalStateException.class, () -> DB.inTransaction(c -> {
            members.create(c, Member.unsaved("Rollback Check", email, null, false));
            throw new IllegalStateException("something went wrong after the insert");
        }));

        assertEquals("something went wrong after the insert", e.getMessage());
        assertTrue(DB.inTransaction(c -> members.findByEmail(c, email)).isEmpty(), "the insert must have been undone");
    }

    @Test
    @DisplayName("a successful transaction commits: another connection sees the change")
    void successCommits() {
        String email = "commit.check@example.com";
        Member saved = DB.inTransaction(c -> members.create(c, Member.unsaved("Commit Check", email, null, false)));
        try {
            assertEquals(saved, DB.inTransaction(c -> members.findByEmail(c, email)).orElseThrow());
        } finally {
            DB.inTransaction(c -> members.delete(c, saved.memberId()));
        }
        assertTrue(DB.inTransaction(c -> members.findByEmail(c, email)).isEmpty());
    }

    @Test
    @DisplayName("a wrong password is reported as CONNECTION, not as a raw SQLException")
    void badLoginTranslated() {
        Database wrong = new Database(DB.url(), "postgres", "definitely-wrong");

        DataAccessException e = assertThrows(DataAccessException.class, () -> wrong.inTransaction(c -> null));

        assertEquals(DataAccessException.Reason.CONNECTION, e.reason());
    }
}
