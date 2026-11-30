#!/usr/bin/env bash
# =============================================================================
# maquina-remote.sh — roda NA máquina (chamado por maquina.sh via SSH).
# Lê o .env, faz login no ECR, sobe o compose da máquina e confere a saúde.
# Se a versão nova do serviço principal (app/chat/front) não ficar saudável,
# volta para a tag anterior (self-rollback).
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
[[ -f .env ]] || { echo "[remote] ERRO: .env não encontrado" >&2; exit 1; }
set -a; . ./.env; set +a
: "${MACHINE:?}" "${ENVIRONMENT:?}" "${COMPOSE_FILE_PATH:?}"
ONLY_SERVICE="${ONLY_SERVICE:-}"
log() { echo "[remote:$MACHINE] $*"; }

# COMPOSE_FILE_PATH aceita mais de um arquivo separado por ":" (ex.: um override)
COMPOSE=(docker compose --env-file .env --project-directory .)
IFS=: read -ra compose_files <<< "$COMPOSE_FILE_PATH"
for f in "${compose_files[@]}"; do COMPOSE+=(-f "$f"); done
# O front só entra depois que o repositório do front publicar a primeira imagem
[[ "$MACHINE" == borda && -n "${FRONT_IMAGE_TAG:-}" ]] && COMPOSE+=(--profile front)

# --- serviço principal de cada máquina e verificação de saúde --------------------
case "$MACHINE" in
  monolito) MAIN=app;  TAG_KEY=APP_IMAGE_TAG ;;
  chat)     MAIN=chat; TAG_KEY=CHAT_IMAGE_TAG ;;
  borda)    MAIN="";   TAG_KEY="" ;;
  *) echo "[remote] máquina desconhecida: $MACHINE" >&2; exit 1 ;;
esac
[[ "$ONLY_SERVICE" == front ]] && { MAIN=front; TAG_KEY=FRONT_IMAGE_TAG; }

healthy() {
  case "${MAIN:-borda}" in
    app)   curl -fsS http://localhost:8080/actuator/health ;;
    chat)  curl -fsS http://localhost:3000/health ;;
    front) "${COMPOSE[@]}" exec -T front wget -q -O /dev/null http://127.0.0.1:3000/ ;;
    # Keycloak pela porta interna e Kong pelo próprio healthcheck (com domínio, o Caddy não usa a :8000)
    borda) curl -fsS http://localhost:8180/realms/raiji && "${COMPOSE[@]}" exec -T kong kong health ;;
  esac
}

wait_healthy() { # <tentativas>
  for _ in $(seq 1 "$1"); do
    healthy >/dev/null 2>&1 && return 0
    sleep 10
  done
  return 1
}

if [[ -n "${ECR_REGISTRY:-}" ]]; then
  aws ecr get-login-password --region "${AWS_REGION:?}" \
    | docker login --username AWS --password-stdin "$ECR_REGISTRY" >/dev/null && log "login ECR ok"
fi

STATE=".state-${MAIN:-infra}"
PREVIOUS_TAG="$(cat "$STATE" 2>/dev/null || true)"
CURRENT_TAG="${TAG_KEY:+${!TAG_KEY:-}}"

if [[ -n "$ONLY_SERVICE" ]]; then
  log "atualizando só o serviço $ONLY_SERVICE ..."
  "${COMPOSE[@]}" pull --quiet "$ONLY_SERVICE"
  "${COMPOSE[@]}" up -d --no-deps "$ONLY_SERVICE"
else
  log "baixando imagens e subindo ..."
  "${COMPOSE[@]}" pull --quiet --ignore-buildable
  "${COMPOSE[@]}" up -d --build --remove-orphans
fi

# --- borda: ajustes no Keycloak e configuração nova do Kong --------------------------
if [[ "$MACHINE" == borda && -z "$ONLY_SERVICE" ]]; then
  kcadm=("${COMPOSE[@]}" exec -T keycloak /opt/keycloak/bin/kcadm.sh)
  configured=false
  for _ in $(seq 1 36); do
    if "${kcadm[@]}" config credentials --server http://localhost:8080 --realm master \
         --user admin --password "$KEYCLOAK_ADMIN_PASSWORD" >/dev/null 2>&1; then
      # 0) login (pt-BR, roles padrão, PKCE) + Google e e-mail (Resend) se os segredos existirem.
      #    Roda antes do passo 2, porque redefine a lista de retornos do client raiji-api.
      KEYCLOAK_URL=http://localhost:8180 KC_ADMIN_PASSWORD="$KEYCLOAK_ADMIN_PASSWORD" \
        GOOGLE_CLIENT_ID="${GOOGLE_CLIENT_ID:-}" GOOGLE_CLIENT_SECRET="${GOOGLE_CLIENT_SECRET:-}" \
        RESEND_API_KEY="${RESEND_API_KEY:-}" RESEND_FROM="${RESEND_FROM:-}" \
        ./scripts/keycloak-configure-auth.sh
      # 1) o client raiji-admin passa a usar o segredo do GitHub (o do raiji-realm.json é público)
      id="$("${kcadm[@]}" get clients -r raiji -q clientId=raiji-admin --fields id --format csv --noquotes 2>/dev/null | head -n1 | tr -d '\r')"
      [[ -n "$id" ]] && "${kcadm[@]}" update "clients/$id" -r raiji -s "secret=$KEYCLOAK_ADMIN_CLIENT_SECRET" >/dev/null
      # 2) o login do app volta para o endereço público do front
      id="$("${kcadm[@]}" get clients -r raiji -q clientId=raiji-api --fields id --format csv --noquotes 2>/dev/null | head -n1 | tr -d '\r')"
      if [[ -n "$id" && -n "${PUBLIC_FRONT_URL:-}" ]]; then
        uris="$("${kcadm[@]}" get "clients/$id" -r raiji --fields redirectUris 2>/dev/null \
          | jq -c --arg u "${PUBLIC_FRONT_URL%/}/*" '(.redirectUris // []) + [$u] | unique')"
        "${kcadm[@]}" update "clients/$id" -r raiji -s "redirectUris=$uris" >/dev/null
      fi
      configured=true
      break
    fi
    sleep 10
  done
  $configured || { echo "[remote] ERRO: não consegui configurar o Keycloak (KEYCLOAK_ADMIN_PASSWORD?)" >&2; exit 1; }
  log "Keycloak configurado (login, segredo do raiji-admin e endereço do front)"
  # O kong-init gera o kong.yml com os IPs atuais; o Kong recarrega a configuração
  "${COMPOSE[@]}" up -d --force-recreate kong-init >/dev/null
  "${COMPOSE[@]}" wait kong-init >/dev/null 2>&1 || true
  "${COMPOSE[@]}" restart kong >/dev/null
fi

log "aguardando ficar saudável ..."
if wait_healthy 36; then
  [[ -n "$CURRENT_TAG" ]] && echo "$CURRENT_TAG" > "$STATE"
  log "saudável ✔"
  exit 0
fi

echo "[remote] ERRO: não ficou saudável." >&2
"${COMPOSE[@]}" logs --tail 60 ${MAIN:+"$MAIN"} >&2 || true
if [[ -n "$MAIN" && -n "$PREVIOUS_TAG" && "$PREVIOUS_TAG" != "$CURRENT_TAG" ]]; then
  echo "[remote] voltando $MAIN para a versão anterior ($PREVIOUS_TAG) ..." >&2
  sed -i "s/^$TAG_KEY=.*/$TAG_KEY=$PREVIOUS_TAG/" .env
  set -a; . ./.env; set +a
  "${COMPOSE[@]}" up -d --no-deps "$MAIN" || true
elif [[ -n "$MAIN" ]]; then
  echo "[remote] sem versão anterior: parando $MAIN para não servir versão quebrada." >&2
  "${COMPOSE[@]}" stop "$MAIN" || true
fi
exit 1
