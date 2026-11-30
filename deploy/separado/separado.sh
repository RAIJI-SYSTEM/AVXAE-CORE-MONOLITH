#!/usr/bin/env bash
# Sobe/derruba as "máquinas" da simulação. Uso: ./separado.sh up|down|status|stop <m>|start <m>|destroy
set -euo pipefail
cd "$(dirname "$0")"
ORDER=(rabbitmq keycloak s3 monolito chat kong)
dc() { docker compose -f "$1.yml" "${@:2}"; }
case "${1:-}" in
  up)      for m in "${ORDER[@]}"; do echo "== $m"; dc "$m" up -d --build; done ;;
  down)    for ((i=${#ORDER[@]}-1; i>=0; i--)); do dc "${ORDER[$i]}" stop; done ;;
  status)  docker ps -a --filter name=sep- --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' ;;
  stop)    dc "${2:?máquina}" stop ;;
  start)   dc "${2:?máquina}" start ;;
  destroy) for m in "${ORDER[@]}"; do dc "$m" down -v; done ;;
  *) echo "uso: $0 up|down|status|stop <máquina>|start <máquina>|destroy"; exit 1 ;;
esac
