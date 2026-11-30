# Deploy na AWS

O Raiji roda na AWS em **três máquinas (EC2)** na mesma rede privada. Cada
aplicação tem o seu próprio deploy (GitHub Actions no repositório dela), e uma
máquina pode cair sem derrubar as outras.

```
                        Internet
                           │  http://IP  (ou https://app.… e https://api.… com domínio)
┌─────────── BORDA (IP fixo) ────────────────────────┐
│  Caddy ─┬─ front (Next.js)                          │
│         └─ Kong ─┬─ /api   ──────────┐              │
│                  ├─ /chat  ─────┐    │              │
│                  └─ /realms → Keycloak (+ Postgres) │
│  RabbitMQ (eventos entre os serviços)               │
└─────────────────────────────────┼────┼──────────────┘
          rede privada da AWS     │    │
┌──── CHAT ───────────┐   ┌──── MONOLITO ──────────────┐
│ chat + Mongo         │   │ monolito + Postgres/PostGIS │
└──────────────────────┘   └─────────────────────────────┘
```

| Cai… | Continua funcionando |
|---|---|
| monolito | login, front e chat. Os avisos de push ficam na fila e são entregues quando ele volta |
| chat | todo o monolito. Os avisos de carona para o chat ficam na fila |
| Keycloak | quem já está logado continua usando (o Kong confere o token sozinho) |
| borda | nada: é a entrada única |

A mesma separação pode ser testada no computador: [deploy/separado](../deploy/separado/README.md).

## Quem publica o quê

| Repositório | Gatilho | Workflow | Máquina |
|---|---|---|---|
| monolith | push na `develop` | `Deploy DEV (develop -> AWS dev)` | monolito |
| monolith | mudança em `kong/`, `keycloak/`, `rabbitmq/`, `postgres/`, `deploy/aws/borda.yml`, `deploy/aws/Caddyfile` na `develop`, ou botão *Run workflow* | `Deploy BORDA` | borda |
| chat | push na `main` | `Deploy DEV (main -> AWS chat)` | chat |
| front | push na `main` | `Deploy DEV (main -> AWS front)` | borda (só o container do front) |

Cada deploy: testes → imagem no ECR (`raiji-app`, `raiji-chat`, `raiji-front`,
tags `dev-<commit>` e `dev-current`) → entra na máquina (monolito e chat **pela
borda**: eles não aceitam conexão da internet) → sobe → confere a saúde. Se a
versão nova não ficar saudável, a máquina volta sozinha para a anterior.

Arquivos: [deploy/aws/](../deploy/aws/) (compose de cada máquina),
[scripts/aws/maquina.sh](../scripts/aws/maquina.sh) (roda no GitHub) e
[scripts/aws/maquina-remote.sh](../scripts/aws/maquina-remote.sh) (roda na máquina).
Os repositórios do chat e do front usam esses mesmos scripts (baixam da `develop`
do monolith).

## Primeiro deploy

### 1. Criar a infra (uma vez)

No **CloudShell** da AWS (ícone `>_` no console, já logado; região Ohio/us-east-2):

```bash
git clone https://github.com/RAIJI-SYSTEM/AVXAE-CORE-MONOLITH.git
cd AVXAE-CORE-MONOLITH && git switch develop
./scripts/aws/bootstrap-aws.sh --env dev
```

Cria os repositórios do ECR, o papel das máquinas, os grupos de rede (interno e
público), a chave SSH, as três máquinas e o IP fixo da borda. No final mostra
**exatamente** o que cadastrar no GitHub. Baixe a chave SSH
(`~/.ssh/raiji-dev-pem`; no CloudShell: *Actions → Download file*) e guarde num
gerenciador de senhas.

Tamanhos e região: [infra/aws/aws-config.env](../infra/aws/aws-config.env).
Mudou o tamanho? Rode o bootstrap de novo.

### 2. Usuário da AWS para o GitHub

IAM → Users → *Create user* `github-actions-raiji` (só acesso por programa) com
esta política, e gere uma *access key*:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["ecr:GetAuthorizationToken", "sts:GetCallerIdentity"], "Resource": "*" },
    { "Effect": "Allow",
      "Action": ["ecr:BatchCheckLayerAvailability", "ecr:GetDownloadUrlForLayer", "ecr:BatchGetImage",
                 "ecr:PutImage", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
                 "ecr:CompleteLayerUpload", "ecr:DescribeImages"],
      "Resource": "arn:aws:ecr:*:*:repository/raiji-*" }
  ]
}
```

### 3. Cadastrar no GitHub

Settings → Secrets and variables → Actions. Gere as senhas com
`openssl rand -hex 24` (sem aspas simples).

**Variables** (aba *Variables*):

| Nome | monolith | chat | front |
|---|---|---|---|
| `AWS_EC2_HOST_DEV` (IP fixo da borda) | ✔ | ✔ | ✔ |
| `PUBLIC_API_URL_DEV` (`http://IP:8000`) | ✔ | ✔ | ✔ |
| `PUBLIC_FRONT_URL_DEV` (`http://IP`) | ✔ | | ✔ |
| `PRIVATE_IP_BORDA_DEV` | ✔ | ✔ | |
| `PRIVATE_IP_MONOLITO_DEV` | ✔ | | |
| `PRIVATE_IP_CHAT_DEV` | ✔ | ✔ | |
| `STRIPE_PUBLISHABLE_KEY_DEV` (opcional, `pk_test_`) | | | ✔ |
| `RESEND_FROM_DEV` (opcional, ex.: `Raiji <nao-responda@seudominio.com.br>`) | ✔ | | |
| `GUARDIAN_ENABLED` (`true` liga o vigia a cada 10 min) | opcional | | |

**Secrets**:

| Nome | Onde | monolith | chat | front |
|---|---|---|---|---|
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | repositório | ✔ | ✔ | ✔ |
| `AWS_SSH_KEY_DEV` (conteúdo da `.pem`) | Environment `dev` | ✔ | ✔ | ✔ |
| `DB_PASSWORD_DEV` | Environment `dev` | ✔ | | |
| `KEYCLOAK_ADMIN_PASSWORD_DEV` (admin do Keycloak) | Environment `dev` | ✔ | | |
| `KEYCLOAK_ADMIN_CLIENT_SECRET_DEV` (client `raiji-admin`) | Environment `dev` | ✔ | | |
| `STRIPE_API_KEY_DEV` (opcional, só `sk_test_`) | Environment `dev` | ✔ | | |
| `GOOGLE_CLIENT_ID_DEV`, `GOOGLE_CLIENT_SECRET_DEV` (opcional: "Continuar com Google") | Environment `dev` | ✔ | | |
| `RESEND_API_KEY_DEV` (opcional: e-mails do app e do Keycloak) | Environment `dev` | ✔ | | |

Sem `RESEND_API_KEY_DEV`, nenhum e-mail sai da AWS (confirmação de e-mail e "esqueci a
senha" ficam desligados). Sem as chaves do Google, o botão do Google não funciona lá.

### 4. Publicar, nesta ordem

1. monolith → Actions → **Deploy BORDA** → *Run workflow* (dev).
2. monolith → push na `develop` (ou *Run workflow* em **Deploy DEV**).
3. chat → push na `main`.
4. front → push na `main`.

Depois disso, cada push publica só a sua aplicação.

## Segurança do ambiente de testes

- O repositório é público: na AWS o admin do Keycloak usa `KEYCLOAK_ADMIN_PASSWORD_DEV`
  e o client `raiji-admin` usa `KEYCLOAK_ADMIN_CLIENT_SECRET_DEV` (o deploy da borda
  aplica os dois; os valores do `raiji-realm.json` só valem no computador).
- Só a borda aceita conexão da internet (22, 80, 443, 8000). Keycloak (8180),
  RabbitMQ (5672), monolito (8080) e chat (3000) só na rede privada.
- O RabbitMQ usa o usuário de desenvolvimento (`raiji`), acessível só pela rede privada.
- O usuário `teste`/`teste123` do realm existe também na AWS (os testes automáticos usam).
- Modos de teste (em `deploy-dev.yml`): CNPJs fantasia ligados; verificação da CNH real.

## Dia a dia

- **Economizar créditos:** EC2 → Instances → selecione as três → *Stop*. Para voltar,
  *Start*: o IP da borda e os IPs privados não mudam.
- **Entrar numa máquina:** `ssh -i ~/.ssh/raiji-dev-pem ubuntu@<IP da borda>`; monolito e
  chat pela borda: `ssh -i ~/.ssh/raiji-dev-pem -J ubuntu@<IP da borda> ubuntu@<IP privado>`
  (a chave precisa estar no `ssh-agent`: `ssh-add ~/.ssh/raiji-dev-pem`).
- **Console do Keycloak:** `ssh -i ~/.ssh/raiji-dev-pem -L 8180:localhost:8180 ubuntu@<IP da borda>`
  e abra `http://localhost:8180` (usuário `admin`, senha `KEYCLOAK_ADMIN_PASSWORD_DEV`).
- **Voltar o monolito para a versão anterior:** Actions → **Rollback (manual)**.

## HTTPS (necessário para o app no celular e o PWA)

Sem HTTPS o navegador bloqueia notificações, localização e instalação do PWA, e o
Android bloqueia conexões HTTP. O Caddy da borda pega e renova os certificados
sozinho (Let's Encrypt); só precisa de um **domínio** apontando para a borda.

1. **Domínio:** um seu (ex.: `seudominio.com.br`) ou subdomínios grátis
   (ex.: DuckDNS). São dois nomes: um para o app e um para a API.
2. **DNS:** crie dois registros **A** com o IP fixo da borda:
   `app.seudominio.com.br` e `api.seudominio.com.br`. Espere propagar
   (`dig +short app.seudominio.com.br` deve mostrar o IP).
3. **GitHub, variables:**
   - monolith: `FRONT_SITE_DEV=app.seudominio.com.br` e `API_SITE_DEV=api.seudominio.com.br`
   - nos três repositórios: `PUBLIC_API_URL_DEV=https://api.seudominio.com.br`
     e `PUBLIC_FRONT_URL_DEV=https://app.seudominio.com.br`
4. **Publicar de novo:** Deploy BORDA (o Caddy pede os certificados e o Keycloak passa
   a assinar os tokens com o endereço novo), depois chat e front (usam o endereço da API).
5. **App Android:** gere o APK com `MOBILE_API_URL=https://app.seudominio.com.br` e
   `NEXT_PUBLIC_KEYCLOAK_URL=https://api.seudominio.com.br`.

Depois disso a porta 8000 deixa de ser usada (a API fica em `https://api.…`).

## Login com Google

O Google conversa com o **Keycloak** (não com o front). No Google Cloud Console →
APIs e serviços:

1. **Credenciais → o cliente OAuth (tipo "Aplicativo da Web") → URIs de redirecionamento
   autorizados:** acrescente `https://api.seudominio.com.br/realms/raiji/broker/google/endpoint`
   (mantenha o de `localhost` para o desenvolvimento).
2. **Tela de consentimento / Branding → Domínios autorizados:** `seudominio.com.br`.
3. Para qualquer pessoa entrar (não só os "usuários de teste"), **publique** o app na tela
   de consentimento. Com os escopos básicos (e-mail e perfil) não precisa de verificação.
4. Cadastre `GOOGLE_CLIENT_ID_DEV` e `GOOGLE_CLIENT_SECRET_DEV` no monolith e rode o
  **Deploy BORDA**.
