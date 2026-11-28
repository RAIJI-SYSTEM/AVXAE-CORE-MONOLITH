package com.raiji.users.company;

import java.util.Optional;
import java.util.UUID;

/**
 * Outros módulos dizem se a empresa ainda tem algo em andamento (encomendas, pedidos no mural,
 * fretes). Enquanto tiver, ela não pode ser excluída.
 */
public interface CompanyActivity {

    /** Motivo para não excluir agora (ex.: "2 encomendas em andamento"), ou vazio. */
    Optional<String> blockingReason(UUID companyId);
}
