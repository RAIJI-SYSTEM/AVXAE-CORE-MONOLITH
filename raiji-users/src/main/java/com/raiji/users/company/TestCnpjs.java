package com.raiji.users.company;

import java.util.List;
import java.util.Optional;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

/**
 * CNPJs FANTASIA para testes (raiji.companies.test-cnpjs=true, desligado por padrão): são aceitos
 * sem consultar a Receita. Têm dígitos verificadores válidos; os outros CNPJs continuam sendo
 * consultados normalmente. Nunca ligue em produção.
 */
@Component
public class TestCnpjs {

    public static final List<CnpjInfo> ALL = List.of(
            new CnpjInfo("99000001000101", "MERCADO BOM PRECO TESTE LTDA", "Mercado Bom Preço (teste)", "ATIVA", false,
                    "Comércio varejista de mercadorias em geral", "São Paulo", "SP"),
            new CnpjInfo("99000002000148", "DISTRIBUIDORA RAPIDA TESTE LTDA", "Distribuidora Rápida (teste)", "ATIVA", false,
                    "Comércio atacadista de mercadorias em geral", "Campinas", "SP"),
            new CnpjInfo("99000003000192", "ANA DOCES TESTE 00000000000", "Ana Doces (teste)", "ATIVA", true,
                    "Fabricação de produtos de padaria e confeitaria", "Jundiaí", "SP"));

    private final boolean enabled;

    public TestCnpjs(@Value("${raiji.companies.test-cnpjs:false}") boolean enabled) {
        this.enabled = enabled;
    }

    public boolean enabled() {
        return enabled;
    }

    public Optional<CnpjInfo> find(String cnpj) {
        return enabled ? ALL.stream().filter(c -> c.cnpj().equals(cnpj)).findFirst() : Optional.empty();
    }

    public List<CnpjInfo> list() {
        return enabled ? ALL : List.of();
    }
}
