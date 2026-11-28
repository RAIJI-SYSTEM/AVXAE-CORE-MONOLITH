-- Gestão das empresas: telefone de contato, convite por código (WhatsApp) e exclusão.

ALTER TABLE companies ADD COLUMN IF NOT EXISTS phone VARCHAR(20);

-- Excluída (deleted_at) libera o CNPJ para um novo cadastro
ALTER TABLE companies DROP CONSTRAINT IF EXISTS companies_cnpj_key;
CREATE UNIQUE INDEX IF NOT EXISTS uq_companies_cnpj_active ON companies (cnpj) WHERE deleted_at IS NULL;

-- Código de convite: vale uma vez, por 7 dias. Quem entra com ele vira gestor.
CREATE TABLE company_invite_codes (
    id           UUID PRIMARY KEY,
    company_id   UUID NOT NULL REFERENCES companies(id),
    code         VARCHAR(9) NOT NULL,
    created_by   VARCHAR(64),
    created_at   TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    expires_at   TIMESTAMP WITH TIME ZONE NOT NULL,
    used_by      VARCHAR(64),
    used_at      TIMESTAMP WITH TIME ZONE,
    revoked_at   TIMESTAMP WITH TIME ZONE,
    updated_by   VARCHAR(64),
    updated_at   TIMESTAMP WITH TIME ZONE,
    deleted_at   TIMESTAMP WITH TIME ZONE,
    version      BIGINT NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX uq_company_invite_codes_code ON company_invite_codes (code);
CREATE INDEX idx_company_invite_codes_company ON company_invite_codes (company_id);
