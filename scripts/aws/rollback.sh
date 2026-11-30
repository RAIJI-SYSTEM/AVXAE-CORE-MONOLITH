#!/usr/bin/env bash
# =============================================================================
# rollback.sh — volta o MONOLITO para a versão anterior:
#   0) confere se EXISTE versão anterior (<env>-previous no ECR);
#      sem anterior -> falha (não há para onde voltar)
#   1) RETAG no ECR: <env>-previous -> <env>-current (sem re-upload)
#   2) troca a imagem na máquina do monolito (pela borda) + health-gate
#   3) SMOKE completo pela URL pública
#
# Uso: ./scripts/aws/rollback.sh [--auto]
# Requer (env): ENVIRONMENT, BORDA_HOST, TARGET_IP (IP privado do monolito),
#   SSH_PRIVATE_KEY, AWS_REGION_NAME, BASE_URL, SMOKE_USERNAME/SMOKE_PASSWORD
# =============================================================================
set -euo pipefail

: "${ENVIRONMENT:?ENVIRONMENT obrigatório (dev|homolog)}"
: "${BORDA_HOST:?BORDA_HOST obrigatório}"
: "${TARGET_IP:?TARGET_IP obrigatório (IP privado do monolito)}"
: "${SSH_PRIVATE_KEY:?SSH_PRIVATE_KEY obrigatório}"
: "${AWS_REGION_NAME:?AWS_REGION_NAME obrigatório}"
: "${BASE_URL:?BASE_URL obrigatório (URL pública da API)}"
REPO="${ECR_REPOSITORY:-raiji-app}"
AUTO="${1:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
log() { echo "[rollback:$ENVIRONMENT] $*"; }
die() { echo "[rollback:$ENVIRONMENT] ERRO: $*" >&2; exit 1; }

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" || die "aws sts falhou"
ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION_NAME}.amazonaws.com"

# --- 0) Existe versão anterior? ----------------------------------------------------
PREV="$(aws ecr describe-images --region "$AWS_REGION_NAME" --repository-name "$REPO" \
  --image-ids imageTag="${ENVIRONMENT}-previous" \
  --query 'imageDetails[0].imageTags[0]' --output text 2>/dev/null || true)"
[[ -n "$PREV" && "$PREV" != "None" ]] \
  || die "não existe versão anterior (${ENVIRONMENT}-previous) — corrija e publique uma versão nova."

# --- 1) RETAG ------------------------------------------------------------------------
log "retag ${ENVIRONMENT}-previous -> ${ENVIRONMENT}-current ..."
"$SCRIPT_DIR/ecr-retag.sh" "$ECR_REGISTRY/$REPO" "${ENVIRONMENT}-previous" "${ENVIRONMENT}-current" \
  --region "$AWS_REGION_NAME" || die "retag falhou"

# --- 2) Troca a imagem na máquina do monolito ------------------------------------------
MACHINE=monolito ONLY_SERVICE=app TAG_KEY=APP_IMAGE_TAG TAG_VALUE="${ENVIRONMENT}-current" \
  "$SCRIPT_DIR/maquina.sh" || die "a versão anterior não ficou saudável"

# --- 3) SMOKE completo -----------------------------------------------------------------
log "smoke test completo em $BASE_URL ..."
SMOKE_USERNAME="${SMOKE_USERNAME:-teste}" SMOKE_PASSWORD="${SMOKE_PASSWORD:-teste123}" \
BASE_URL="$BASE_URL" "$SCRIPT_DIR/../smoke-test.sh" --parallel --retries 6 --retry-delay 10 \
  || die "smoke pós-rollback falhou — intervenção manual necessária (veja docs/DEPLOY.md)"

log "rollback concluído. Ambiente restaurado: $BASE_URL"
[[ "$AUTO" == "--auto" ]] && log "(executado automaticamente)"
exit 0
