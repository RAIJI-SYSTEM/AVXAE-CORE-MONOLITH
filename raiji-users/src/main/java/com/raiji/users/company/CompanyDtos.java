package com.raiji.users.company;

import java.time.Instant;
import java.util.List;
import java.util.UUID;

import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;

/** Contratos HTTP das empresas. */
public final class CompanyDtos {

    private CompanyDtos() {
    }

    public record RegisterCompanyRequest(@NotBlank(message = "Informe o CNPJ.") String cnpj) {}

    public record InviteMemberRequest(
            @NotBlank(message = "Informe o e-mail.") @Email(message = "E-mail inválido.") @Size(max = 254) String email,
            @Size(max = 150) String name) {}

    public record UpdateCompanyRequest(
            @Size(max = 200, message = "Nome muito longo.") String tradeName,
            @Pattern(regexp = "^$|^[0-9+()\\-\\s]{8,20}$", message = "Telefone inválido.") String phone) {}

    public record ChangeRoleRequest(@NotNull(message = "Escolha o papel.") MemberRole role) {}

    public record TransferOwnershipRequest(@NotNull(message = "Escolha quem será o dono.") UUID memberId) {}

    public record JoinRequest(@NotBlank(message = "Informe o código.") @Size(max = 20) String code) {}

    public record InviteCodeResponse(UUID id, String code, Instant expiresAt, Instant createdAt) {
        static InviteCodeResponse of(CompanyInviteCode c) {
            return new InviteCodeResponse(c.getId(), c.getCode(), c.getExpiresAt(), c.getCreatedAt());
        }
    }

    /** CNPJ fantasia aceito sem consultar a Receita (só com raiji.companies.test-cnpjs=true) */
    public record TestCnpjResponse(String cnpj, String cnpjFormatted, String name, CompanyKind kind, String city,
                                   String state, boolean registered) {}

    public record CnpjPreview(String cnpj, String cnpjFormatted, String legalName, String tradeName,
                              CompanyKind kind, String registrationStatus, boolean active,
                              String mainActivity, String city, String state, boolean alreadyRegistered) {}

    public record CompanyResponse(UUID id, String cnpj, String cnpjFormatted, String legalName, String tradeName,
                                  String displayName, CompanyKind kind, String registrationStatus,
                                  String mainActivity, String city, String state, String phone, MemberRole myRole) {
        static CompanyResponse of(Company c, MemberRole myRole) {
            return new CompanyResponse(c.getId(), c.getCnpj(), Cnpj.format(c.getCnpj()), c.getLegalName(),
                    c.getTradeName(), c.displayName(), c.getKind(), c.getRegistrationStatus(), c.getMainActivity(),
                    c.getCity(), c.getState(), c.getPhone(), myRole);
        }
    }

    public record MemberResponse(UUID id, String email, String displayName, MemberRole role, MemberStatus status,
                                 Instant invitedAt, Instant joinedAt, boolean you) {
        static MemberResponse of(CompanyMember m, String viewerSub) {
            return new MemberResponse(m.getId(), m.getEmail(), m.getDisplayName(), m.getRole(), m.getStatus(),
                    m.getInvitedAt(), m.getJoinedAt(), viewerSub != null && viewerSub.equals(m.getUserSub()));
        }
    }

    public record CompanyDetailResponse(CompanyResponse company, List<MemberResponse> members) {}

    public record InviteResponse(UUID memberId, UUID companyId, String companyName, String cnpjFormatted,
                                 CompanyKind kind, Instant invitedAt) {}
}
