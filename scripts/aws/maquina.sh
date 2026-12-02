#!/usr/bin/env bash
# =============================================================================
# maquina.sh — publica uma das máquinas do Raiji na AWS (roda no GitHub Actions).
#
# Máquinas: borda (pública, com IP fixo) | monolito | chat (só rede privada).
# Monolito e chat não aceitam SSH da internet: a conexão passa pela borda
# (ProxyCommand), usando o IP privado de cada uma.
#
# Requer (env):
#   MACHINE           borda | monolito | chat
#   ENVIRONMENT       dev | homolog
#   BORDA_HOST        IP público (Elastic IP) da borda
#   TARGET_IP         IP privado da máquina alvo (vazio = a própria borda)
#   SSH_PRIVATE_KEY   chave .pem das máquinas
#   AWS_REGION_NAME   região (lida de infra/aws/aws-config.env)
# Modo completo (padrão):
#   SYNC              caminhos (relativos ao repositório) copiados para a máquina
#   COMPOSE_FILE      arquivo compose da máquina (dentro de SYNC)
#   ENV_FILE          arquivo local com o .env da máquina (gerado pelo workflow)
# Modo "só um serviço" (ex.: o front, publicado pelo repositório do front):
#   ONLY_SERVICE      nome do serviço no compose
#   TAG_KEY/TAG_VALUE chave do .env com a tag da imagem e o novo valor
# =============================================================================
set -euo pipefail

: "${MACHINE:?MACHINE obrigatório (borda|monolito|chat)}"
: "${ENVIRONMENT:?ENVIRONMENT obrigatório}"
: "${BORDA_HOST:?BORDA_HOST obrigatório (IP público da borda)}"
: "${SSH_PRIVATE_KEY:?SSH_PRIVATE_KEY obrigatório}"
: "${AWS_REGION_NAME:?AWS_REGION_NAME obrigatório}"
TARGET_IP="${TARGET_IP:-}"
ONLY_SERVICE="${ONLY_SERVICE:-}"
# Valores colados no GitHub às vezes trazem espaço/TAB/quebra de linha invisíveis
trim() { local v="$1"; v="${v#"${v%%[![:space:]]*}"}"; printf '%s' "${v%"${v##*[![:space:]]}"}"; }
BORDA_HOST="$(trim "$BORDA_HOST")"
TARGET_IP="$(trim "$TARGET_IP")"
IPV4='^[0-9]{1,3}(\.[0-9]{1,3}){3}$'
[[ "$BORDA_HOST" =~ $IPV4 ]] || { echo "[$MACHINE:$ENVIRONMENT] ERRO: AWS_EC2_HOST_* inválido: '$BORDA_HOST' (só o IP, ex.: 3.147.99.55)" >&2; exit 1; }
[[ -z "$TARGET_IP" || "$TARGET_IP" =~ $IPV4 ]] || { echo "[$MACHINE:$ENVIRONMENT] ERRO: PRIVATE_IP_* inválido: '$TARGET_IP'" >&2; exit 1; }

log() { echo "[$MACHINE:$ENVIRONMENT] $*"; }
die() { echo "[$MACHINE:$ENVIRONMENT] ERRO: $*" >&2; exit 1; }

REMOTE_DIR="/opt/raiji/$ENVIRONMENT/$MACHINE"
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" || die "aws sts falhou (credenciais AWS)"
ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION_NAME}.amazonaws.com"

# --- SSH (direto na borda; pela borda até monolito/chat) ------------------------
KEY_FILE="$(mktemp)"
umask 077; printf '%s\n' "$SSH_PRIVATE_KEY" > "$KEY_FILE"
trap 'rm -f "$KEY_FILE"' EXIT
SSH_OPTS=(-i "$KEY_FILE" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=20)
if [[ -n "$TARGET_IP" ]]; then
  SSH_OPTS+=(-o "ProxyCommand=ssh -i $KEY_FILE -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -W %h:%p ubuntu@$BORDA_HOST")
  TARGET="ubuntu@$TARGET_IP"
else
  TARGET="ubuntu@$BORDA_HOST"
fi
remote() { ssh "${SSH_OPTS[@]}" "$TARGET" "$@"; }

log "conectando em $TARGET ${TARGET_IP:+(pela borda $BORDA_HOST)} ..."
for _ in $(seq 1 18); do remote true 2>/dev/null && break; sleep 10; done
remote true || die "sem conexão SSH com $TARGET (confira AWS_SSH_KEY_* e o IP)"
remote "command -v docker >/dev/null" || die "Docker ainda não está instalado na máquina (aguarde o user-data do bootstrap)"

if [[ -n "$ONLY_SERVICE" ]]; then
  # --- Só um serviço: troca a tag no .env que já está na máquina ----------------
  : "${TAG_KEY:?TAG_KEY obrigatório}" "${TAG_VALUE:?TAG_VALUE obrigatório}"
  [[ "$TAG_KEY" =~ ^[A-Z_]+$ && "$TAG_VALUE" =~ ^[A-Za-z0-9._-]+$ ]] || die "TAG_KEY/TAG_VALUE inválidos"
  remote "test -f '$REMOTE_DIR/.env'" || die "a máquina $MACHINE ainda não foi publicada (rode o deploy dela antes)"
  log "atualizando $TAG_KEY=$TAG_VALUE ..."
  remote "cd '$REMOTE_DIR' && (grep -q '^$TAG_KEY=' .env && sed -i 's/^$TAG_KEY=.*/$TAG_KEY=$TAG_VALUE/' .env || echo '$TAG_KEY=$TAG_VALUE' >> .env)"
else
  # --- Completo: copia os arquivos e grava o .env --------------------------------
  : "${SYNC:?SYNC obrigatório}" "${COMPOSE_FILE:?COMPOSE_FILE obrigatório}" "${ENV_FILE:?ENV_FILE obrigatório}"
  [[ -f "$ENV_FILE" ]] || die "ENV_FILE não encontrado: $ENV_FILE"
  log "copiando arquivos ($SYNC) ..."
  remote "mkdir -p '$REMOTE_DIR'"
  # shellcheck disable=SC2086
  tar czf - --exclude='.env' --exclude='target' --exclude='node_modules' $SYNC scripts/aws/maquina-remote.sh \
    | remote "tar xzf - -C '$REMOTE_DIR'"
  log "gravando .env (umask 077) ..."
  {
    cat "$ENV_FILE"
    echo "MACHINE=$MACHINE"
    echo "ENVIRONMENT=$ENVIRONMENT"
    echo "COMPOSE_FILE_PATH=$COMPOSE_FILE"
    echo "ECR_REGISTRY=$ECR_REGISTRY"
    echo "AWS_REGION=$AWS_REGION_NAME"
  } | remote "umask 077; cat > '$REMOTE_DIR/.env.new' && \
      { [ -f '$REMOTE_DIR/.env' ] && grep -E '^[A-Z_]+_IMAGE_TAG=' '$REMOTE_DIR/.env' | while IFS= read -r l; do k=\${l%%=*}; grep -q \"^\$k=\" '$REMOTE_DIR/.env.new' || echo \"\$l\" >> '$REMOTE_DIR/.env.new'; done; true; } && \
      mv '$REMOTE_DIR/.env.new' '$REMOTE_DIR/.env'"
fi

log "subindo ..."
remote "cd '$REMOTE_DIR' && chmod +x scripts/aws/maquina-remote.sh && ONLY_SERVICE='$ONLY_SERVICE' ./scripts/aws/maquina-remote.sh" \
  || die "a máquina não ficou saudável (veja o log acima)"
log "concluído."
