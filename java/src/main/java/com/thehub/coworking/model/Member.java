package com.thehub.coworking.model;

import java.time.OffsetDateTime;
import java.util.Locale;
import java.util.Objects;

/**
 * A person who uses The Hub (table hub.member).
 *
 * <p>A record: an immutable value. To change a member, create a changed copy with the
 * {@code with...} methods and pass it to {@code MemberDao.update}.
 *
 * @param memberId          database key; null until the member has been saved
 * @param companyId         the member's company, or null (freelancers)
 * @param fullName          the member's name
 * @param email             unique, stored lower-case
 * @param invoiceToCompany  true if invoices are addressed to the company
 * @param createdAt         set by the database; null until saved
 */
public record Member(Integer memberId,
                     Integer companyId,
                     String fullName,
                     String email,
                     boolean invoiceToCompany,
                     OffsetDateTime createdAt) {

    public Member {
        Objects.requireNonNull(fullName, "fullName");
        Objects.requireNonNull(email, "email");
        // The database stores emails lower-case (it refuses anything else). Normalising
        // here means "Kojo@Example.com" and "kojo@example.com" are treated as the same person.
        email = email.trim().toLowerCase(Locale.ROOT);
    }

    /** A member that has not been saved yet. */
    public static Member unsaved(String fullName, String email, Integer companyId, boolean invoiceToCompany) {
        return new Member(null, companyId, fullName, email, invoiceToCompany, null);
    }

    public Member withFullName(String newName) {
        return new Member(memberId, companyId, newName, email, invoiceToCompany, createdAt);
    }

    public Member withEmail(String newEmail) {
        return new Member(memberId, companyId, fullName, newEmail, invoiceToCompany, createdAt);
    }

    public Member withCompany(Integer newCompanyId, boolean newInvoiceToCompany) {
        return new Member(memberId, newCompanyId, fullName, email, newInvoiceToCompany, createdAt);
    }
}
