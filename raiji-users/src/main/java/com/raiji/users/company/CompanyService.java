package com.raiji.users.company;

import java.time.Instant;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import java.util.function.Function;
import java.util.stream.Collectors;

import java.security.SecureRandom;
import java.time.Duration;
import java.util.Optional;

import com.raiji.users.company.CompanyDtos.CnpjPreview;
import com.raiji.users.company.CompanyDtos.InviteCodeResponse;
import com.raiji.users.company.CompanyDtos.TestCnpjResponse;
import com.raiji.users.company.CompanyDtos.UpdateCompanyRequest;
import com.raiji.users.company.CompanyDtos.CompanyDetailResponse;
import com.raiji.users.company.CompanyDtos.CompanyResponse;
import com.raiji.users.company.CompanyDtos.InviteResponse;
import com.raiji.users.company.CompanyDtos.MemberResponse;
import org.springframework.http.HttpStatus;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

/**
 * Empresas (PJ):
 * <ul>
 *   <li>Cadastro pelo CNPJ: consulta a Receita (BrasilAPI); só CNPJ ATIVO. Quem cadastra vira OWNER.</li>
 *   <li>Vários gestores: qualquer membro ativo convida por e-mail; a pessoa aceita no app
 *       entrando com aquele e-mail (verificado).</li>
 *   <li>Qualquer membro ativo cria pedidos, aprova pagamentos e convida (por e-mail ou código).</li>
 *   <li>Dono (OWNER, pode haver mais de um): edita a empresa, muda papéis, remove gestores e exclui a
 *       empresa. Sempre sobra pelo menos um dono.</li>
 *   <li>A empresa não tem frota/funcionários motoristas: quem dirige é sempre um motorista da plataforma.</li>
 * </ul>
 */
@Service
public class CompanyService {

    private static final List<MemberStatus> OPEN = List.of(MemberStatus.INVITED, MemberStatus.ACTIVE);

    private final CompanyRepository companies;
    private final CompanyMemberRepository members;
    private final CnpjLookup cnpjLookup;
    private final CompanyInviteMailer inviteMailer;
    private final CompanyInviteCodeRepository codes;
    private final TestCnpjs testCnpjs;
    private final List<CompanyActivity> activities;
    private final SecureRandom random = new SecureRandom();

    /** Código de convite: sem letras/números que se confundem (0/O, 1/I/L) */
    private static final String CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
    static final Duration CODE_TTL = Duration.ofDays(7);
    /** Freio contra gerar códigos sem parar */
    static final int MAX_CODES_PER_DAY = 30;

    public CompanyService(CompanyRepository companies, CompanyMemberRepository members,
                          CnpjLookup cnpjLookup, CompanyInviteMailer inviteMailer, CompanyInviteCodeRepository codes,
                          TestCnpjs testCnpjs, List<CompanyActivity> activities) {
        this.companies = companies;
        this.members = members;
        this.cnpjLookup = cnpjLookup;
        this.inviteMailer = inviteMailer;
        this.codes = codes;
        this.testCnpjs = testCnpjs;
        this.activities = activities;
    }

    /** CNPJs fantasia aceitos sem a Receita (vazio quando a chave de testes está desligada). */
    @Transactional(readOnly = true)
    public List<TestCnpjResponse> testCnpjs() {
        return testCnpjs.list().stream().map(c -> new TestCnpjResponse(c.cnpj(), Cnpj.format(c.cnpj()), c.tradeName(),
                c.mei() ? CompanyKind.MEI : CompanyKind.EMPRESA, c.city(), c.state(),
                companies.findByCnpjAndDeletedAtIsNull(c.cnpj()).isPresent())).toList();
    }

    /** Prévia: o que a Receita diz desse CNPJ (para a pessoa confirmar antes de cadastrar). */
    @Transactional(readOnly = true)
    public CnpjPreview preview(String rawCnpj) {
        String cnpj = validCnpj(rawCnpj);
        CnpjInfo info = consultar(cnpj);
        return new CnpjPreview(cnpj, Cnpj.format(cnpj), info.legalName(), info.tradeName(),
                info.mei() ? CompanyKind.MEI : CompanyKind.EMPRESA, info.registrationStatus(), info.active(),
                info.mainActivity(), info.city(), info.state(),
                companies.findByCnpjAndDeletedAtIsNull(cnpj).isPresent());
    }

    @Transactional
    public CompanyResponse register(Jwt jwt, String rawCnpj) {
        String cnpj = validCnpj(rawCnpj);
        if (companies.findByCnpjAndDeletedAtIsNull(cnpj).isPresent()) {
            throw new ResponseStatusException(HttpStatus.CONFLICT,
                    "Esta empresa já está cadastrada no Raiji. Peça a um dos gestores para convidar você.");
        }
        String email = verifiedEmail(jwt);
        CnpjInfo info = consultar(cnpj);
        if (!info.active()) {
            throw new ResponseStatusException(HttpStatus.UNPROCESSABLE_ENTITY,
                    "O CNPJ não está ativo na Receita Federal (situação: "
                            + (info.registrationStatus() == null ? "desconhecida" : info.registrationStatus()) + ").");
        }

        Company company = new Company();
        company.setCnpj(cnpj);
        company.setLegalName(info.legalName() == null ? "Empresa " + Cnpj.format(cnpj) : info.legalName());
        company.setTradeName(info.tradeName());
        company.setKind(info.mei() ? CompanyKind.MEI : CompanyKind.EMPRESA);
        company.setRegistrationStatus(info.registrationStatus());
        company.setMainActivity(truncate(info.mainActivity(), 255));
        company.setCity(info.city());
        company.setState(info.state() == null ? null : info.state().toUpperCase(Locale.ROOT));
        company.setVerifiedAt(Instant.now());
        company = companies.save(company);

        CompanyMember owner = new CompanyMember();
        owner.setCompanyId(company.getId());
        owner.setUserSub(jwt.getSubject());
        owner.setEmail(email);
        owner.setDisplayName(jwt.getClaimAsString("name"));
        owner.setRole(MemberRole.OWNER);
        owner.setStatus(MemberStatus.ACTIVE);
        owner.setJoinedAt(Instant.now());
        members.save(owner);

        return CompanyResponse.of(company, MemberRole.OWNER);
    }

    @Transactional(readOnly = true)
    public List<CompanyResponse> mine(String userSub) {
        List<CompanyMember> minhas = members.findByUserSubAndStatus(userSub, MemberStatus.ACTIVE);
        Map<UUID, Company> porId = companies.findAllById(minhas.stream().map(CompanyMember::getCompanyId).toList())
                .stream().filter(c -> c.getDeletedAt() == null)
                .collect(Collectors.toMap(Company::getId, Function.identity()));
        return minhas.stream().filter(m -> porId.containsKey(m.getCompanyId()))
                .map(m -> CompanyResponse.of(porId.get(m.getCompanyId()), m.getRole()))
                .sorted(Comparator.comparing(CompanyResponse::displayName, String.CASE_INSENSITIVE_ORDER))
                .toList();
    }

    @Transactional(readOnly = true)
    public CompanyDetailResponse get(UUID companyId, String userSub) {
        Company company = companies.findById(companyId).filter(c -> c.getDeletedAt() == null)
                .orElseThrow(this::naoEncontrada);
        CompanyMember eu = members.findByCompanyIdAndUserSubAndStatus(companyId, userSub, MemberStatus.ACTIVE)
                .orElseThrow(this::naoEncontrada);
        List<MemberResponse> lista = members.findByCompanyIdAndStatusIn(companyId, OPEN).stream()
                .sorted(Comparator.comparing((CompanyMember m) -> m.getRole() != MemberRole.OWNER)
                        .thenComparing(m -> m.getStatus() != MemberStatus.ACTIVE)
                        .thenComparing(CompanyMember::getEmail))
                .map(m -> MemberResponse.of(m, userSub)).toList();
        return new CompanyDetailResponse(CompanyResponse.of(company, eu.getRole()), lista);
    }

    /** Qualquer membro ativo convida alguém por e-mail. */
    @Transactional
    public MemberResponse invite(UUID companyId, Jwt jwt, String rawEmail, String name) {
        Company company = companies.findById(companyId).filter(c -> c.getDeletedAt() == null)
                .orElseThrow(this::naoEncontrada);
        if (!members.existsByCompanyIdAndUserSubAndStatus(companyId, jwt.getSubject(), MemberStatus.ACTIVE)) {
            throw naoEncontrada();
        }
        String email = rawEmail.trim().toLowerCase(Locale.ROOT);
        if (members.findOpenByEmail(companyId, email, OPEN).isPresent()) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Esta pessoa já é membro ou já foi convidada.");
        }
        CompanyMember invite = new CompanyMember();
        invite.setCompanyId(companyId);
        invite.setEmail(email);
        invite.setDisplayName(name == null || name.isBlank() ? null : name.trim());
        invite.setRole(MemberRole.MEMBER);
        invite.setStatus(MemberStatus.INVITED);
        invite.setInvitedBy(jwt.getSubject());
        invite.setInvitedAt(Instant.now());
        invite = members.save(invite);
        inviteMailer.sendInvite(invite, company, jwt.getClaimAsString("name"));
        return MemberResponse.of(invite, jwt.getSubject());
    }

    /** Convites pendentes para o e-mail (verificado) de quem está logado. */
    @Transactional(readOnly = true)
    public List<InviteResponse> myInvites(Jwt jwt) {
        String email = emailOrNull(jwt);
        if (email == null) return List.of();
        return members.findByEmailAndStatus(email, MemberStatus.INVITED).stream()
                .map(m -> companies.findById(m.getCompanyId()).filter(c -> c.getDeletedAt() == null)
                        .map(c -> new InviteResponse(m.getId(), c.getId(), c.displayName(), Cnpj.format(c.getCnpj()),
                                c.getKind(), m.getInvitedAt()))
                        .orElse(null))
                .filter(i -> i != null).toList();
    }

    @Transactional
    public CompanyResponse acceptInvite(UUID memberId, Jwt jwt) {
        CompanyMember invite = meuConvite(memberId, jwt);
        if (members.existsByCompanyIdAndUserSubAndStatus(invite.getCompanyId(), jwt.getSubject(), MemberStatus.ACTIVE)) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Você já é membro desta empresa.");
        }
        invite.setUserSub(jwt.getSubject());
        if (invite.getDisplayName() == null) invite.setDisplayName(jwt.getClaimAsString("name"));
        invite.setStatus(MemberStatus.ACTIVE);
        invite.setJoinedAt(Instant.now());
        members.save(invite);
        Company company = companies.findById(invite.getCompanyId()).orElseThrow(this::naoEncontrada);
        return CompanyResponse.of(company, invite.getRole());
    }

    @Transactional
    public void declineInvite(UUID memberId, Jwt jwt) {
        CompanyMember invite = meuConvite(memberId, jwt);
        invite.setStatus(MemberStatus.DECLINED);
        members.save(invite);
    }

    /**
     * Remove um membro (ou cancela um convite). O dono remove qualquer um; quem não é dono só
     * sai (remove a si mesmo). Um dono só sai se houver outro dono.
     */
    @Transactional
    public void removeMember(UUID companyId, UUID memberId, String userSub) {
        CompanyMember eu = members.findByCompanyIdAndUserSubAndStatus(companyId, userSub, MemberStatus.ACTIVE)
                .orElseThrow(this::naoEncontrada);
        CompanyMember alvo = members.findById(memberId)
                .filter(m -> m.getCompanyId().equals(companyId) && OPEN.contains(m.getStatus()))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "Membro não encontrado."));
        boolean souEu = alvo.getId().equals(eu.getId());
        if (souEu && eu.getRole() == MemberRole.OWNER && donos(companyId) <= 1) {
            throw new ResponseStatusException(HttpStatus.CONFLICT,
                    "Você é o único dono. Passe o cargo de dono para alguém antes de sair.");
        }
        if (!souEu && eu.getRole() != MemberRole.OWNER) {
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Só o dono da empresa remove outros membros.");
        }
        alvo.setStatus(MemberStatus.REMOVED);
        members.save(alvo);
    }

    // ------------------------------------------------------------------ apoio

    // ------------------------------------------------------------------ gestão (dono)

    @Transactional
    public CompanyResponse update(UUID companyId, String userSub, UpdateCompanyRequest body) {
        Company company = ativa(companyId);
        exigirDono(companyId, userSub);
        String nome = body.tradeName() == null ? null : body.tradeName().trim();
        company.setTradeName(nome == null || nome.isEmpty() ? null : nome);
        String fone = body.phone() == null ? null : body.phone().trim();
        company.setPhone(fone == null || fone.isEmpty() ? null : fone);
        return CompanyResponse.of(companies.save(company), MemberRole.OWNER);
    }

    /** Busca de novo os dados na Receita (razão social, situação, atividade, cidade). */
    @Transactional
    public CompanyResponse refresh(UUID companyId, String userSub) {
        Company company = ativa(companyId);
        exigirDono(companyId, userSub);
        CnpjInfo info = consultar(company.getCnpj());
        if (info.legalName() != null) company.setLegalName(info.legalName());
        company.setKind(info.mei() ? CompanyKind.MEI : CompanyKind.EMPRESA);
        company.setRegistrationStatus(info.registrationStatus() == null ? "DESCONHECIDA" : info.registrationStatus());
        company.setMainActivity(truncate(info.mainActivity(), 255));
        company.setCity(info.city());
        company.setState(info.state() == null ? null : info.state().toUpperCase(Locale.ROOT));
        company.setVerifiedAt(Instant.now());
        return CompanyResponse.of(companies.save(company), MemberRole.OWNER);
    }

    /** Dono torna um gestor dono (ou volta a gestor). Sempre sobra pelo menos um dono. */
    @Transactional
    public MemberResponse changeRole(UUID companyId, UUID memberId, MemberRole role, String userSub) {
        ativa(companyId);
        exigirDono(companyId, userSub);
        CompanyMember alvo = membroAtivo(companyId, memberId);
        if (alvo.getRole() == MemberRole.OWNER && role != MemberRole.OWNER && donos(companyId) <= 1) {
            throw new ResponseStatusException(HttpStatus.CONFLICT,
                    "A empresa precisa de pelo menos um dono. Torne outra pessoa dona antes.");
        }
        alvo.setRole(role);
        return MemberResponse.of(members.save(alvo), userSub);
    }

    /** Passa o cargo de dono: a pessoa escolhida vira dona e eu viro gestor. */
    @Transactional
    public CompanyDetailResponse transferOwnership(UUID companyId, UUID memberId, String userSub) {
        ativa(companyId);
        CompanyMember eu = exigirDono(companyId, userSub);
        CompanyMember alvo = membroAtivo(companyId, memberId);
        if (alvo.getId().equals(eu.getId())) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Escolha outra pessoa.");
        }
        alvo.setRole(MemberRole.OWNER);
        eu.setRole(MemberRole.MEMBER);
        members.save(alvo);
        members.save(eu);
        return get(companyId, userSub);
    }

    /** Exclui a empresa (só sem nada em andamento). Os pedidos antigos continuam no histórico. */
    @Transactional
    public void delete(UUID companyId, String userSub) {
        Company company = ativa(companyId);
        exigirDono(companyId, userSub);
        for (CompanyActivity a : activities) {
            Optional<String> motivo = a.blockingReason(companyId);
            if (motivo.isPresent()) {
                throw new ResponseStatusException(HttpStatus.CONFLICT,
                        "Não dá para excluir agora: " + motivo.get() + ". Conclua ou cancele antes.");
            }
        }
        Instant agora = Instant.now();
        for (CompanyMember m : members.findByCompanyIdAndStatusIn(companyId, OPEN)) {
            m.setStatus(MemberStatus.REMOVED);
            members.save(m);
        }
        for (CompanyInviteCode c : codes.findUsable(companyId, agora)) {
            c.setRevokedAt(agora);
            codes.save(c);
        }
        company.setDeletedAt(agora);
        companies.save(company);
    }

    // ------------------------------------------------------------------ convite por código

    /** Gera um código de uso único (7 dias) para mandar por WhatsApp. Qualquer membro ativo. */
    @Transactional
    public InviteCodeResponse createInviteCode(UUID companyId, String userSub) {
        ativa(companyId);
        exigirMembro(companyId, userSub);
        Instant agora = Instant.now();
        if (codes.countByCompanyIdAndCreatedAtAfter(companyId, agora.minus(Duration.ofDays(1))) >= MAX_CODES_PER_DAY) {
            throw new ResponseStatusException(HttpStatus.TOO_MANY_REQUESTS,
                    "Muitos códigos gerados hoje. Use um dos que ainda valem.");
        }
        CompanyInviteCode c = new CompanyInviteCode();
        c.setCompanyId(companyId);
        c.setCode(novoCodigo());
        c.setExpiresAt(agora.plus(CODE_TTL));
        return InviteCodeResponse.of(codes.save(c));
    }

    @Transactional(readOnly = true)
    public List<InviteCodeResponse> inviteCodes(UUID companyId, String userSub) {
        ativa(companyId);
        exigirMembro(companyId, userSub);
        return codes.findUsable(companyId, Instant.now()).stream().map(InviteCodeResponse::of).toList();
    }

    @Transactional
    public void revokeInviteCode(UUID companyId, UUID codeId, String userSub) {
        ativa(companyId);
        exigirMembro(companyId, userSub);
        CompanyInviteCode c = codes.findById(codeId).filter(x -> x.getCompanyId().equals(companyId))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "Código não encontrado."));
        if (c.getRevokedAt() == null && c.getUsedAt() == null) {
            c.setRevokedAt(Instant.now());
            codes.save(c);
        }
    }

    /** Entrar na empresa com o código: vira gestor. */
    @Transactional
    public CompanyResponse join(String rawCode, Jwt jwt) {
        String email = verifiedEmail(jwt);
        String code = normalizarCodigo(rawCode);
        Instant agora = Instant.now();
        CompanyInviteCode c = codes.findByCodeForUpdate(code).filter(x -> x.usable(agora))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND,
                        "Código inválido ou vencido. Peça um novo a quem convidou você."));
        Company company = ativa(c.getCompanyId());
        if (members.existsByCompanyIdAndUserSubAndStatus(company.getId(), jwt.getSubject(), MemberStatus.ACTIVE)) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Você já participa desta empresa.");
        }
        // Já havia convite por e-mail para esta pessoa: aproveita ele
        CompanyMember m = members.findOpenByEmail(company.getId(), email, OPEN).orElseGet(CompanyMember::new);
        if (m.getId() == null) {
            m.setCompanyId(company.getId());
            m.setEmail(email);
            m.setRole(MemberRole.MEMBER);
            m.setInvitedBy(c.getCreatedBy());
            m.setInvitedAt(c.getCreatedAt());
        }
        m.setUserSub(jwt.getSubject());
        if (m.getDisplayName() == null) m.setDisplayName(jwt.getClaimAsString("name"));
        m.setStatus(MemberStatus.ACTIVE);
        m.setJoinedAt(agora);
        members.save(m);
        c.setUsedBy(jwt.getSubject());
        c.setUsedAt(agora);
        codes.save(c);
        return CompanyResponse.of(company, m.getRole());
    }

    private String novoCodigo() {
        for (int tentativa = 0; tentativa < 10; tentativa++) {
            StringBuilder sb = new StringBuilder(9);
            for (int i = 0; i < 8; i++) {
                if (i == 4) sb.append('-');
                sb.append(CODE_ALPHABET.charAt(random.nextInt(CODE_ALPHABET.length())));
            }
            if (!codes.existsByCode(sb.toString())) return sb.toString();
        }
        throw new IllegalStateException("Não foi possível gerar um código de convite.");
    }

    /** "k7qm 4xpt" -> "K7QM-4XPT" */
    static String normalizarCodigo(String raw) {
        String s = raw == null ? "" : raw.toUpperCase(Locale.ROOT).replaceAll("[^A-Z0-9]", "");
        return s.length() == 8 ? s.substring(0, 4) + "-" + s.substring(4) : s;
    }

    // ------------------------------------------------------------------ apoio

    private Company ativa(UUID companyId) {
        return companies.findById(companyId).filter(c -> c.getDeletedAt() == null).orElseThrow(this::naoEncontrada);
    }

    private CompanyMember exigirMembro(UUID companyId, String userSub) {
        return members.findByCompanyIdAndUserSubAndStatus(companyId, userSub, MemberStatus.ACTIVE)
                .orElseThrow(this::naoEncontrada);
    }

    private CompanyMember exigirDono(UUID companyId, String userSub) {
        CompanyMember eu = exigirMembro(companyId, userSub);
        if (eu.getRole() != MemberRole.OWNER) {
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Só quem é dono da empresa pode fazer isso.");
        }
        return eu;
    }

    private CompanyMember membroAtivo(UUID companyId, UUID memberId) {
        return members.findById(memberId)
                .filter(m -> m.getCompanyId().equals(companyId) && m.getStatus() == MemberStatus.ACTIVE)
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "Membro não encontrado."));
    }

    private long donos(UUID companyId) {
        return members.countByCompanyIdAndRoleAndStatus(companyId, MemberRole.OWNER, MemberStatus.ACTIVE);
    }

    private CompanyMember meuConvite(UUID memberId, Jwt jwt) {
        String email = verifiedEmail(jwt);
        return members.findById(memberId)
                .filter(m -> m.getStatus() == MemberStatus.INVITED && m.getEmail().equalsIgnoreCase(email))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "Convite não encontrado."));
    }

    private CnpjInfo consultar(String cnpj) {
        Optional<CnpjInfo> fantasia = testCnpjs.find(cnpj);
        if (fantasia.isPresent()) return fantasia.get();
        try {
            return cnpjLookup.find(cnpj).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND,
                    "CNPJ não encontrado na Receita Federal."));
        } catch (CnpjLookup.CnpjLookupUnavailableException e) {
            throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE,
                    "A consulta de CNPJ está fora do ar. Tente de novo em alguns minutos.");
        }
    }

    private static String validCnpj(String raw) {
        String cnpj = Cnpj.normalize(raw);
        if (!Cnpj.isValid(cnpj)) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "CNPJ inválido.");
        }
        return cnpj;
    }

    private static String emailOrNull(Jwt jwt) {
        String email = jwt.getClaimAsString("email");
        Boolean verified = jwt.getClaimAsBoolean("email_verified");
        if (email == null || email.isBlank() || !Boolean.TRUE.equals(verified)) return null;
        return email.trim().toLowerCase(Locale.ROOT);
    }

    private static String verifiedEmail(Jwt jwt) {
        String email = emailOrNull(jwt);
        if (email == null) {
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Confirme o seu e-mail antes de gerenciar empresas.");
        }
        return email;
    }

    private ResponseStatusException naoEncontrada() {
        return new ResponseStatusException(HttpStatus.NOT_FOUND, "Empresa não encontrada.");
    }

    private static String truncate(String s, int max) {
        return s == null || s.length() <= max ? s : s.substring(0, max);
    }
}
