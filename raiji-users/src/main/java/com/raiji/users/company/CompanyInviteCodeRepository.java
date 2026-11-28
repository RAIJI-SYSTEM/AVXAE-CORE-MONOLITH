package com.raiji.users.company;

import java.time.Instant;
import java.util.List;
import java.util.Optional;
import java.util.UUID;

import jakarta.persistence.LockModeType;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Lock;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;

public interface CompanyInviteCodeRepository extends JpaRepository<CompanyInviteCode, UUID> {

    @Lock(LockModeType.PESSIMISTIC_WRITE)
    @Query("select c from CompanyInviteCode c where c.code = :code")
    Optional<CompanyInviteCode> findByCodeForUpdate(@Param("code") String code);

    boolean existsByCode(String code);

    @Query("select c from CompanyInviteCode c where c.companyId = :companyId and c.usedAt is null and c.revokedAt is null "
            + "and c.deletedAt is null and c.expiresAt > :now order by c.createdAt desc")
    List<CompanyInviteCode> findUsable(@Param("companyId") UUID companyId, @Param("now") Instant now);

    long countByCompanyIdAndCreatedAtAfter(UUID companyId, Instant after);
}
