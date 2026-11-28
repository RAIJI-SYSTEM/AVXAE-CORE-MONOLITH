package com.raiji.deliveries.freight;

import java.util.List;
import java.util.UUID;

import com.raiji.deliveries.freight.FreightDtos.AcceptDirectRequest;
import com.raiji.deliveries.freight.FreightDtos.CreateFreightRequest;
import com.raiji.deliveries.freight.FreightDtos.DeclineRequest;
import com.raiji.deliveries.freight.FreightDtos.FreightResponse;
import com.raiji.deliveries.freight.FreightDtos.OfferResponse;
import jakarta.validation.Valid;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

/**
 * Propostas DIRETAS de frete (o pedido aberto a vários motoristas fica no mural: /api/board).
 * Empresa (qualquer membro):
 *   POST   /api/companies/{companyId}/freight-requests          { targetDriverSub, offeredPrice, ... }
 *   GET    /api/companies/{companyId}/freight-requests
 *   GET    /api/freight-requests/{id}/offers                    ofertas dos fretes públicos antigos (histórico)
 *   POST   /api/freight-requests/{id}/cancel
 * Motorista:
 *   GET    /api/freight-requests/for-me                         propostas diretas para mim
 *   POST   /api/freight-requests/{id}/accept   { vehicleId }    aceita a proposta direta
 *   POST   /api/freight-requests/{id}/decline  { reason }       recusa a proposta direta
 * Ambos: GET /api/freight-requests/{id}
 */
@RestController
@PreAuthorize("isAuthenticated()")
public class FreightController {

    private final FreightService service;

    public FreightController(FreightService service) {
        this.service = service;
    }

    @PostMapping("/api/companies/{companyId}/freight-requests")
    @ResponseStatus(HttpStatus.CREATED)
    public FreightResponse create(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID companyId,
                                  @Valid @RequestBody CreateFreightRequest body) {
        return service.create(companyId, jwt.getSubject(), body);
    }

    @GetMapping("/api/companies/{companyId}/freight-requests")
    public List<FreightResponse> listForCompany(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID companyId) {
        return service.listForCompany(companyId, jwt.getSubject());
    }

    @GetMapping("/api/freight-requests/for-me")
    @PreAuthorize("hasRole('DRIVER')")
    public List<FreightResponse> forMe(@AuthenticationPrincipal Jwt jwt) {
        return service.forMe(jwt.getSubject());
    }

    @GetMapping("/api/freight-requests/{id}")
    public FreightResponse get(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return service.get(id, jwt.getSubject());
    }

    @PostMapping("/api/freight-requests/{id}/cancel")
    public FreightResponse cancel(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return service.cancel(id, jwt.getSubject());
    }

    @GetMapping("/api/freight-requests/{id}/offers")
    public List<OfferResponse> offers(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return service.offersFor(id, jwt.getSubject());
    }

    @PostMapping("/api/freight-requests/{id}/accept")
    @PreAuthorize("hasRole('DRIVER')")
    public FreightResponse acceptDirect(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                        @Valid @RequestBody AcceptDirectRequest body) {
        return service.acceptDirect(id, jwt.getSubject(), jwt.getClaimAsString("name"), body.vehicleId());
    }

    @PostMapping("/api/freight-requests/{id}/decline")
    @PreAuthorize("hasRole('DRIVER')")
    public FreightResponse declineDirect(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                         @Valid @RequestBody(required = false) DeclineRequest body) {
        return service.declineDirect(id, jwt.getSubject(), body == null ? null : body.reason());
    }
}
