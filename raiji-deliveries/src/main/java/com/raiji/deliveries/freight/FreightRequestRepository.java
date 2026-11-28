package com.raiji.deliveries.freight;

import java.util.List;
import java.util.Optional;
import java.util.UUID;

import jakarta.persistence.LockModeType;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Lock;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;

public interface FreightRequestRepository extends JpaRepository<FreightRequest, UUID> {

    @Lock(LockModeType.PESSIMISTIC_WRITE)
    @Query("select f from FreightRequest f where f.id = :id")
    Optional<FreightRequest> findByIdForUpdate(@Param("id") UUID id);

    List<FreightRequest> findByCompanyIdAndDeletedAtIsNullOrderByCreatedAtDesc(UUID companyId);

    List<FreightRequest> findByTargetDriverSubAndStatusAndDeletedAtIsNullOrderByDesiredDateAsc(
            String targetDriverSub, FreightStatus status);

}
