#!/usr/bin/env bash
# =============================================================================
# Sobe a observabilidade na AWS (Grafana + Prometheus + Loki), do seu PC:
#   * máquina do chat: parte central (deploy/aws/observabilidade/central.yml)
#   * as 3 máquinas:   agente (promtail, node-exporter, probe-exporter)
#   * borda:           Caddy encaminha https://api.<domínio>/grafana para o Grafana
#
# Uso:
#   KEY_FILE=~/.ssh/raiji-dev-pem ./scripts/aws/observabilidade.sh
#   (variáveis opcionais: ENVIRONMENT=dev BORDA_HOST BORDA_IP MONOLITO_IP CHAT_IP)
#
# A senha do admin do Grafana é gerada na primeira vez e fica só na máquina do chat:
#   /opt/raiji/<env>/chat/observabilidade/central.env (veja com o comando que o script mostra no fim).
# Rodar de novo é seguro: atualiza os arquivos e recria só o que mudou.
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

ENVIRONMENT=${ENVIRONMENT:-dev}
KEY_FILE=${KEY_FILE:-$HOME/.ssh/raiji-dev-pem}
BORDA_HOST=${BORDA_HOST:-3.147.99.55}
BORDA_IP=${BORDA_IP:-172.31.37.164}
MONOLITO_IP=${MONOLITO_IP:-172.31.30.116}
CHAT_IP=${CHAT_IP:-172.31.30.255}

SSH_BASE=(ssh -i "$KEY_FILE" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 -o LogLevel=ERROR)
run_on() { # run_on <máquina> <comando>
  local machine=$1; shift
  if [[ $machine == borda ]]; then
    "${SSH_BASE[@]}" "ubuntu@$BORDA_HOST" "$@"
  else
    local ip; [[ $machine == monolito ]] && ip=$MONOLITO_IP || ip=$CHAT_IP
    "${SSH_BASE[@]}" -o "ProxyCommand=ssh -i $KEY_FILE -o LogLevel=ERROR -W %h:%p ubuntu@$BORDA_HOST" "ubuntu@$ip" "$@"
  fi
}

STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
OBS=deploy/aws/observabilidade
LOCAL=observability

# --- arquivos comuns (agente) ------------------------------------------------
mkdir -p "$STAGE/agente/exporter" "$STAGE/agente/keycloak-events"
cp "$OBS/agente.yml" "$OBS/promtail.yml" "$STAGE/agente/"
cp "$LOCAL/exporter/Dockerfile" "$LOCAL/exporter/probe_exporter.py" "$STAGE/agente/exporter/"
cp "$LOCAL/keycloak-events/"* "$STAGE/agente/keycloak-events/"

# --- parte central (máquina do chat) -----------------------------------------
mkdir -p "$STAGE/central/dashboards"
cp "$OBS/central.yml" "$OBS/datasources.yml" "$STAGE/central/"
cp "$LOCAL/grafana/provisioning/dashboards/dashboards.yml" "$STAGE/central/"
cp "$LOCAL/grafana/dashboards/"*.json "$STAGE/central/dashboards/"
cp "$LOCAL/prometheus/alerts.yml" "$STAGE/central/"
sed 's/retention_period: 720h/retention_period: 168h/' "$LOCAL/loki/loki-config.yml" > "$STAGE/central/loki-config.yml"
sed -e "s/__ENV__/$ENVIRONMENT/" -e "s/__BORDA_IP__/$BORDA_IP/g" \
    -e "s/__MONOLITO_IP__/$MONOLITO_IP/g" -e "s/__CHAT_IP__/$CHAT_IP/g" \
    "$OBS/prometheus.yml.tmpl" > "$STAGE/central/prometheus.yml"

upload() { # upload <máquina> <pasta local> <destino>
  tar czf - -C "$2" . | run_on "$1" "mkdir -p '$3' && tar xzf - -C '$3'"
}

# --- 1) central no chat --------------------------------------------------------
echo "==> chat: Grafana, Prometheus e Loki"
DIR=/opt/raiji/$ENVIRONMENT/chat/observabilidade
upload chat "$STAGE/central" "$DIR/central"
run_on chat "set -e; cd '$DIR/central'
  umask 077
  if [ ! -f central.env ]; then
    echo \"GRAFANA_ADMIN_PASSWORD=\$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)\" > central.env
  fi
  grep -v '^PUBLIC_API_URL=' central.env > central.env.new || true
  grep '^PUBLIC_API_URL=' ../../.env 2>/dev/null >> central.env.new || echo 'PUBLIC_API_URL=https://api.raijmobi.com.br' >> central.env.new
  mv central.env.new central.env
  docker compose --env-file central.env -f central.yml up -d"

# --- 2) agentes ----------------------------------------------------------------
agent() { # agent <máquina> <rede docker> <variáveis extras...>
  local machine=$1 net=$2; shift 2
  local dir=/opt/raiji/$ENVIRONMENT/$machine/observabilidade/agente
  echo "==> $machine: agente (promtail, node-exporter, probe-exporter)"
  upload "$machine" "$STAGE/agente" "$dir"
  {
    echo "MAQUINA=$machine"
    echo "REDE=$net"
    echo "LOKI_URL=http://$CHAT_IP:3100"
    printf '%s\n' "$@"
  } | run_on "$machine" "set -e; cd '$dir'; umask 077; cat > agente.env
    if [ '$machine' = borda ]; then
      # senha do admin do Keycloak: lida do .env da borda, sem passar por aqui
      grep '^KEYCLOAK_ADMIN_PASSWORD=' ../../.env >> agente.env
      docker compose --env-file agente.env -f agente.yml --profile borda up -d --build
    else
      docker compose --env-file agente.env -f agente.yml up -d --build
    fi"
}

agent borda raiji-borda_default \
  "PROBE_TARGETS=front=http://front:3000/,kong=http://kong:8000/realms/raiji,keycloak=http://keycloak:8080/realms/raiji,monolith=http://$MONOLITO_IP:8080/actuator/health,chat=http://$CHAT_IP:3000/health" \
  "RABBITMQ_MGMT_URL=http://rabbitmq:15672" \
  "RABBITMQ_PASSWORD=raiji123"
agent monolito raiji-monolito_default \
  "POSTGRES_CONTAINER=raiji-monolito-db" "POSTGRES_USER=raiji" "POSTGRES_DB=raiji_app"
agent chat raiji-chat_default \
  "MONGO_CONTAINER=raiji-chat-mongo" "MONGO_DB=raiji"

# --- 3) Caddy da borda: rota /grafana ----------------------------------------------
echo "==> borda: rota /grafana no Caddy"
tar czf - deploy/aws/Caddyfile deploy/aws/borda.yml \
  | run_on borda "set -e; cd /opt/raiji/$ENVIRONMENT/borda && tar xzf - &&
      grep -q '^CHAT_IP=' .env &&
      docker compose --env-file .env --project-directory . -f deploy/aws/borda.yml up -d --no-deps caddy"

echo
echo "Pronto. Grafana: \$(PUBLIC_API_URL)/grafana  (usuário admin)"
echo "Senha do admin:"
echo "  ssh -i $KEY_FILE -o ProxyCommand='ssh -i $KEY_FILE -W %h:%p ubuntu@$BORDA_HOST' ubuntu@$CHAT_IP \\"
echo "    \"grep GRAFANA_ADMIN_PASSWORD /opt/raiji/$ENVIRONMENT/chat/observabilidade/central/central.env\""
