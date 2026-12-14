package com.thehub.coworking.dao;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.thehub.coworking.RolledBackTest;
import com.thehub.coworking.db.DataAccessException;
import com.thehub.coworking.db.DataAccessException.Reason;
import com.thehub.coworking.model.Member;
import java.util.List;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

class MemberDaoTest extends RolledBackTest {

    private final MemberDao members = new MemberDao();

    private Member newMember(String name, String email) {
        return members.create(conn, Member.unsaved(name, email, null, false));
    }

    @Test
    @DisplayName("create returns the generated key and timestamp, and stores the email lower-case")
    void createReturnsGeneratedValues() {
        Member saved = newMember("Ama Test", "Ama.Test@Example.COM");

        assertNotNull(saved.memberId());
        assertNotNull(saved.createdAt());
        assertEquals("ama.test@example.com", saved.email());
    }

    @Test
    @DisplayName("findById and findByEmail (any case) read the member back; unknown keys give empty")
    void readsBack() {
        Member saved = newMember("Ama Test", "ama.test@example.com");

        assertEquals(saved, members.findById(conn, saved.memberId()).orElseThrow());
        assertEquals(saved, members.findByEmail(conn, "  AMA.TEST@example.com ").orElseThrow());
        assertTrue(members.findById(conn, -1).isEmpty());
        assertTrue(members.findByEmail(conn, "nobody@example.com").isEmpty());
    }

    @Test
    @DisplayName("findAll lists the 8 imported members plus new ones, ordered by name")
    void findAllIncludesImportedMembers() {
        newMember("Aaron Test", "aaron@example.com");

        List<Member> all = members.findAll(conn);

        assertEquals(9, all.size());
        assertEquals("Aaron Test", all.get(0).fullName());
        assertTrue(all.stream().anyMatch(m -> m.fullName().equals("Zainab Musah")));
    }

    @Test
    @DisplayName("update saves the changes; updating a member that does not exist returns false")
    void updateSavesChanges() {
        Member saved = newMember("Ama Test", "ama.test@example.com");

        assertTrue(members.update(conn, saved.withFullName("Ama Mensah").withEmail("ama.mensah@example.com")));

        Member reloaded = members.findById(conn, saved.memberId()).orElseThrow();
        assertEquals("Ama Mensah", reloaded.fullName());
        assertEquals("ama.mensah@example.com", reloaded.email());
        assertFalse(members.update(conn, new Member(-1, null, "Ghost", "ghost@example.com", false, null)));
    }

    @Test
    @DisplayName("an email already in use (in any case) is refused as DUPLICATE")
    void duplicateEmailRefused() {
        newMember("Ama Test", "ama.test@example.com");

        DataAccessException e = assertThrows(DataAccessException.class,
                () -> newMember("Someone Else", "AMA.TEST@example.com"));

        assertEquals(Reason.DUPLICATE, e.reason());
        assertEquals("member_email_uk", e.constraint());
    }

    @Test
    @DisplayName("a malformed email is refused as INVALID_DATA by the database CHECK")
    void malformedEmailRefused() {
        DataAccessException e = assertThrows(DataAccessException.class, () -> newMember("Ama Test", "not-an-email"));

        assertEquals(Reason.INVALID_DATA, e.reason());
        assertEquals("member_email_format", e.constraint());
    }

    @Test
    @DisplayName("invoicing a company is refused when the member has no company")
    void invoiceToCompanyNeedsCompany() {
        DataAccessException e = assertThrows(DataAccessException.class,
                () -> members.create(conn, Member.unsaved("Ama Test", "ama.test@example.com", null, true)));

        assertEquals(Reason.INVALID_DATA, e.reason());
        assertEquals("member_invoice_to_company_needs_company", e.constraint());
    }

    @Test
    @DisplayName("a member with no history can be deleted; deleting again returns false")
    void deleteMemberWithoutHistory() {
        Member saved = newMember("Ama Test", "ama.test@example.com");

        assertTrue(members.delete(conn, saved.memberId()));
        assertTrue(members.findById(conn, saved.memberId()).isEmpty());
        assertFalse(members.delete(conn, saved.memberId()));
    }

    @Test
    @DisplayName("a member with bookings and invoices cannot be deleted: REFERENCE")
    void deleteMemberWithHistoryRefused() {
        Member kojo = members.findAll(conn).stream()
                .filter(m -> m.fullName().equals("Kojo Anane")).findFirst().orElseThrow();

        DataAccessException e = assertThrows(DataAccessException.class, () -> members.delete(conn, kojo.memberId()));

        assertEquals(Reason.REFERENCE, e.reason());
    }

    @Test
    @DisplayName("SQL in input is stored and searched as plain text, never executed")
    void inputCannotInjectSql() {
        String hostileName = "Robert'); DROP TABLE hub.member; --";
        Member saved = newMember(hostileName, "bobby@example.com");

        assertEquals(hostileName, members.findById(conn, saved.memberId()).orElseThrow().fullName());
        assertTrue(members.findByEmail(conn, "' OR '1'='1").isEmpty());
        assertEquals(9, members.findAll(conn).size());   // the table is still there, with every row
    }
}
