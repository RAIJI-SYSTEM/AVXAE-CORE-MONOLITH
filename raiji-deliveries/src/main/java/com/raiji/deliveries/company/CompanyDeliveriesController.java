package com.raiji.deliveries.company;

import java.time.Clock;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.Optional;
import java.util.UUID;

import com.raiji.users.company.CompanyActivity;
import com.raiji.users.company.CompanyMembership;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RestController;

/**
 * Painel da empresa: GET /api/companies/{id}/summary (só membros). Os números do mês seguem o
 * calendário de Brasília. Também impede excluir a empresa com algo em andamento.
 */
@RestController
@PreAuthorize("isAuthenticated()")
public class CompanyDeliveriesController {

    /**
     * @param activeDeliveries      encomendas pedidas, aceitas ou a caminho
     * @param awaitingPayment       aceitas e ainda não pagas (e o total, em centavos)
     * @param openRequests          pedidos no mural em aberto
     * @param offersToChoose        ofertas de motoristas esperando a escolha
     * @param pendingProposals      propostas diretas esperando o motorista
     * @param spentMonthCents       pago no mês
     * @param deliveredMonth        entregues no mês
     */
    public record CompanySummary(long activeDeliveries, long awaitingPayment, long awaitingPaymentCents,
                                 long openRequests, long offersToChoose, long pendingProposals,
                                 long spentMonthCents, long deliveredMonth) {}

    private final JdbcClient jdbc;
    private final CompanyMembership membership;
    private final Clock clock;

    public CompanyDeliveriesController(JdbcClient jdbc, CompanyMembership membership, Clock clock) {
        this.jdbc = jdbc;
        this.membership = membership;
        this.clock = clock;
    }

    @GetMapping("/api/companies/{id}/summary")
    @Transactional(readOnly = true)
    public CompanySummary summary(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        membership.requireActiveMember(id, jwt.getSubject());
        LocalDateTime now = LocalDateTime.now(clock);
        ZoneId zone = clock.getZone();
        var monthStart = LocalDate.now(clock).withDayOfMonth(1).atStartOfDay(zone).toInstant();
        return jdbc.sql("""
                SELECT
                  (SELECT count(*) FROM deliveries d WHERE d.company_id = :c AND d.deleted_at IS NULL
                      AND d.status IN ('PENDING', 'CONFIRMED', 'IN_TRANSIT')) AS active_deliveries,
                  (SELECT count(*) FROM deliveries d WHERE d.company_id = :c AND d.deleted_at IS NULL
                      AND d.status = 'CONFIRMED' AND d.payment_status = 'UNPAID' AND d.price > 0) AS awaiting_payment,
                  (SELECT COALESCE(sum(round(d.price * 100) - COALESCE(d.discount_cents, 0)), 0) FROM deliveries d
                      WHERE d.company_id = :c AND d.deleted_at IS NULL AND d.status = 'CONFIRMED'
                      AND d.payment_status = 'UNPAID' AND d.price > 0) AS awaiting_payment_cents,
                  (SELECT count(*) FROM board_requests b WHERE b.company_id = :c AND b.deleted_at IS NULL
                      AND b.status = 'OPEN' AND b.desired_at > :now) AS open_requests,
                  (SELECT count(*) FROM board_offers o JOIN board_requests b ON b.id = o.request_id
                      WHERE b.company_id = :c AND b.deleted_at IS NULL AND b.status = 'OPEN' AND b.desired_at > :now
                      AND o.status = 'PENDING' AND o.deleted_at IS NULL) AS offers_to_choose,
                  (SELECT count(*) FROM freight_requests f WHERE f.company_id = :c AND f.deleted_at IS NULL
                      AND f.status = 'OPEN' AND f.target_driver_sub IS NOT NULL) AS pending_proposals,
                  (SELECT COALESCE(sum(COALESCE(d.paid_amount_cents, round(d.price * 100))), 0) FROM deliveries d
                      WHERE d.company_id = :c AND d.payment_status = 'PAID' AND d.paid_at >= :month) AS spent_month_cents,
                  (SELECT count(*) FROM deliveries d WHERE d.company_id = :c AND d.status = 'DELIVERED'
                      AND d.delivered_at >= :month) AS delivered_month
                """)
                .param("c", id).param("now", now).param("month", java.sql.Timestamp.from(monthStart))
                .query((rs, n) -> new CompanySummary(rs.getLong("active_deliveries"), rs.getLong("awaiting_payment"),
                        rs.getLong("awaiting_payment_cents"), rs.getLong("open_requests"), rs.getLong("offers_to_choose"),
                        rs.getLong("pending_proposals"), rs.getLong("spent_month_cents"), rs.getLong("delivered_month")))
                .single();
    }

    /** Encomendas em andamento, pedidos abertos no mural e propostas diretas abertas impedem excluir. */
    @Component
    static class DeliveriesActivity implements CompanyActivity {

        private final JdbcClient jdbc;
        private final Clock clock;

        DeliveriesActivity(JdbcClient jdbc, Clock clock) {
            this.jdbc = jdbc;
            this.clock = clock;
        }

        @Override
        public Optional<String> blockingReason(UUID companyId) {
            long entregas = count("SELECT count(*) FROM deliveries WHERE company_id = :c AND deleted_at IS NULL "
                    + "AND status IN ('PENDING', 'CONFIRMED', 'IN_TRANSIT')", companyId);
            if (entregas > 0) return Optional.of(plural(entregas, "encomenda em andamento", "encomendas em andamento"));
            long mural = jdbc.sql("SELECT count(*) FROM board_requests WHERE company_id = :c AND deleted_at IS NULL "
                            + "AND status = 'OPEN' AND desired_at > :now")
                    .param("c", companyId).param("now", LocalDateTime.now(clock)).query(Long.class).single();
            if (mural > 0) return Optional.of(plural(mural, "pedido aberto no mural", "pedidos abertos no mural"));
            long fretes = count("SELECT count(*) FROM freight_requests WHERE company_id = :c AND deleted_at IS NULL "
                    + "AND status = 'OPEN'", companyId);
            if (fretes > 0) return Optional.of(plural(fretes, "proposta de frete em aberto", "propostas de frete em aberto"));
            return Optional.empty();
        }

        private long count(String sql, UUID companyId) {
            return jdbc.sql(sql).param("c", companyId).query(Long.class).single();
        }

        private static String plural(long n, String one, String many) {
            return n + " " + (n == 1 ? one : many);
        }
    }
}
