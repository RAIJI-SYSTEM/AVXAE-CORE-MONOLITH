package com.raiji.users.company;

import java.util.List;
import java.util.UUID;

import com.raiji.users.company.CompanyDtos.ChangeRoleRequest;
import com.raiji.users.company.CompanyDtos.CnpjPreview;
import com.raiji.users.company.CompanyDtos.InviteCodeResponse;
import com.raiji.users.company.CompanyDtos.JoinRequest;
import com.raiji.users.company.CompanyDtos.TestCnpjResponse;
import com.raiji.users.company.CompanyDtos.TransferOwnershipRequest;
import com.raiji.users.company.CompanyDtos.UpdateCompanyRequest;
import com.raiji.users.company.CompanyDtos.CompanyDetailResponse;
import com.raiji.users.company.CompanyDtos.CompanyResponse;
import com.raiji.users.company.CompanyDtos.InviteMemberRequest;
import com.raiji.users.company.CompanyDtos.InviteResponse;
import com.raiji.users.company.CompanyDtos.MemberResponse;
import com.raiji.users.company.CompanyDtos.RegisterCompanyRequest;
import jakarta.validation.Valid;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PatchMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

/**
 * GET    /api/companies/cnpj/{cnpj}              prévia na Receita (antes de cadastrar)
 * POST   /api/companies                          { cnpj } cadastra (quem cadastra vira dono)
 * GET    /api/companies/mine                     empresas de que participo
 * GET    /api/companies/{id}                     detalhe + membros (só membros)
 * POST   /api/companies/{id}/members             { email, name } convida (qualquer membro)
 * DELETE /api/companies/{id}/members/{memberId}  remove (dono) / sair (eu mesmo)
 * GET    /api/companies/invites                  convites para o meu e-mail
 * POST   /api/companies/invites/{id}/accept|decline
 * GET    /api/companies/test-cnpjs               CNPJs fantasia (só com a chave de testes)
 * PATCH  /api/companies/{id}                     { tradeName, phone } (dono)
 * POST   /api/companies/{id}/refresh             dados de novo da Receita (dono)
 * DELETE /api/companies/{id}                     exclui (dono; sem nada em andamento)
 * PUT    /api/companies/{id}/members/{mid}/role  { role } (dono)
 * POST   /api/companies/{id}/transfer            { memberId } passa o cargo de dono
 * POST   /api/companies/{id}/invite-codes        gera código (7 dias, uso único)
 * GET    /api/companies/{id}/invite-codes        códigos que ainda valem
 * DELETE /api/companies/{id}/invite-codes/{cid}  cancela o código
 * POST   /api/companies/join                     { code } entra na empresa
 */
@RestController
@RequestMapping("/api/companies")
@PreAuthorize("isAuthenticated()")
public class CompanyController {

    private final CompanyService service;

    public CompanyController(CompanyService service) {
        this.service = service;
    }

    @GetMapping("/cnpj/{cnpj}")
    public CnpjPreview preview(@PathVariable String cnpj) {
        return service.preview(cnpj);
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    public CompanyResponse register(@AuthenticationPrincipal Jwt jwt, @Valid @RequestBody RegisterCompanyRequest body) {
        return service.register(jwt, body.cnpj());
    }

    @GetMapping("/mine")
    public List<CompanyResponse> mine(@AuthenticationPrincipal Jwt jwt) {
        return service.mine(jwt.getSubject());
    }

    @GetMapping("/invites")
    public List<InviteResponse> invites(@AuthenticationPrincipal Jwt jwt) {
        return service.myInvites(jwt);
    }

    @PostMapping("/invites/{memberId}/accept")
    public CompanyResponse accept(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID memberId) {
        return service.acceptInvite(memberId, jwt);
    }

    @PostMapping("/invites/{memberId}/decline")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    public void decline(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID memberId) {
        service.declineInvite(memberId, jwt);
    }

    @GetMapping("/test-cnpjs")
    public List<TestCnpjResponse> testCnpjs() {
        return service.testCnpjs();
    }

    @PostMapping("/join")
    public CompanyResponse join(@AuthenticationPrincipal Jwt jwt, @Valid @RequestBody JoinRequest body) {
        return service.join(body.code(), jwt);
    }

    @PatchMapping("/{id}")
    public CompanyResponse update(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                  @Valid @RequestBody UpdateCompanyRequest body) {
        return service.update(id, jwt.getSubject(), body);
    }

    @PostMapping("/{id}/refresh")
    public CompanyResponse refresh(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return service.refresh(id, jwt.getSubject());
    }

    @DeleteMapping("/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    public void delete(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        service.delete(id, jwt.getSubject());
    }

    @PutMapping("/{id}/members/{memberId}/role")
    public MemberResponse changeRole(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id, @PathVariable UUID memberId,
                                     @Valid @RequestBody ChangeRoleRequest body) {
        return service.changeRole(id, memberId, body.role(), jwt.getSubject());
    }

    @PostMapping("/{id}/transfer")
    public CompanyDetailResponse transfer(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                          @Valid @RequestBody TransferOwnershipRequest body) {
        return service.transferOwnership(id, body.memberId(), jwt.getSubject());
    }

    @PostMapping("/{id}/invite-codes")
    @ResponseStatus(HttpStatus.CREATED)
    public InviteCodeResponse createCode(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return service.createInviteCode(id, jwt.getSubject());
    }

    @GetMapping("/{id}/invite-codes")
    public List<InviteCodeResponse> codes(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return service.inviteCodes(id, jwt.getSubject());
    }

    @DeleteMapping("/{id}/invite-codes/{codeId}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    public void revokeCode(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id, @PathVariable UUID codeId) {
        service.revokeInviteCode(id, codeId, jwt.getSubject());
    }

    @GetMapping("/{id}")
    public CompanyDetailResponse get(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        return service.get(id, jwt.getSubject());
    }

    @PostMapping("/{id}/members")
    @ResponseStatus(HttpStatus.CREATED)
    public MemberResponse invite(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id,
                                 @Valid @RequestBody InviteMemberRequest body) {
        return service.invite(id, jwt, body.email(), body.name());
    }

    @DeleteMapping("/{id}/members/{memberId}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    public void remove(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id, @PathVariable UUID memberId) {
        service.removeMember(id, memberId, jwt.getSubject());
    }
}
