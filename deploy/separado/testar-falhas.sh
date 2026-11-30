#!/usr/bin/env bash
# Demonstração de isolamento: derruba cada "máquina" (./separado.sh up antes) e mostra o que continua.
# Cria 2 usuários de teste (@example.invalid) e apaga no final. Requer: curl, jq, docker.
set -u
cd "$(dirname "$0")"
KC=http://172.17.0.1:8180; GW=http://localhost:8000; MQ=http://127.0.0.1:15673/api; MQA=raiji:raiji123
TS=$(date +%s%N); EMAILS=()
adm() { curl -s -d grant_type=password -d client_id=admin-cli -d username=admin -d password=admin $KC/realms/master/protocol/openid-connect/token | jq -r .access_token; }
mkuser() { # $1 nome, $2 role extra -> id
  local A; A=$(adm); local e="sep-$1-$TS@example.invalid"; EMAILS+=("$e")
  curl -s -o /dev/null -X POST $KC/admin/realms/raiji/users -H "Authorization: Bearer $A" -H 'Content-Type: application/json' \
    -d "{\"username\":\"$e\",\"email\":\"$e\",\"emailVerified\":true,\"enabled\":true,\"firstName\":\"Sep\",\"lastName\":\"$1\",\"credentials\":[{\"type\":\"password\",\"value\":\"Teste123!x\",\"temporary\":false}]}"
  local id; id=$(curl -s "$KC/admin/realms/raiji/users?email=$e&exact=true" -H "Authorization: Bearer $A" | jq -r '.[0].id')
  for r in PASSENGER $2; do
    local role; role=$(curl -s $KC/admin/realms/raiji/roles/$r -H "Authorization: Bearer $A")
    curl -s -o /dev/null -X POST $KC/admin/realms/raiji/users/$id/role-mappings/realm -H "Authorization: Bearer $A" -H 'Content-Type: application/json' -d "[$role]"
  done
  echo $id
}
tok() { curl -s -m 10 $GW/realms/raiji/protocol/openid-connect/token -d grant_type=password -d client_id=raiji-api -d "username=sep-$1-$TS@example.invalid" -d 'password=Teste123!x' | jq -r '.access_token // "SEM_TOKEN"'; }
code() { curl -s -m 15 -o /dev/null -w '%{http_code}' "$@"; }
fila() { docker exec sep-rabbitmq rabbitmqctl list_queues -q --no-table-headers name messages consumers 2>/dev/null | awk -v q="$1" '$1==q {print $2" na fila, "$3" leitor(es)"}'; }
ok() { printf '  %-58s %s\n' "$1" "$2"; }
espera_monolito() { for i in $(seq 1 40); do [ "$(code $GW/actuator/health)" = 200 ] && return; sleep 3; done; }
espera_chat() { for i in $(seq 1 40); do [ "$(code -H "Authorization: Bearer $TA" $GW/chat/users/me)" = 200 ] && return; sleep 3; done; }

echo "== preparação: 2 usuários (Ana passageira, Beto motorista), carro e conversa"
A=$(mkuser ana ""); B=$(mkuser beto DRIVER)
TA=$(tok ana); TB=$(tok beto)
code -H "Authorization: Bearer $TA" $GW/api/me >/dev/null; code -H "Authorization: Bearer $TB" $GW/api/me >/dev/null
code -H "Authorization: Bearer $TB" $GW/chat/users/me >/dev/null
VEH=$(curl -s -X POST $GW/api/vehicles -H "Authorization: Bearer $TB" -H 'Content-Type: application/json' \
  -d "{\"plate\":\"S$(printf %06d $((RANDOM*7)))\",\"type\":\"CARRO\",\"model\":\"Fiat Argo\",\"color\":\"Branco\",\"year\":2024,\"passengerSeats\":4,\"cargoVolumeLiters\":400}" | jq -r .id)
CONV=$(curl -s -X POST $GW/chat/conversations/direct -H "Authorization: Bearer $TA" -H 'Content-Type: application/json' -d "{\"userId\":\"$B\"}" | jq -r '.id // ._id')
ok "veículo do Beto" "${VEH:0:8}"; ok "conversa Ana-Beto" "${CONV:0:8}"
nova_carona() { curl -s -m 15 -X POST $GW/api/rides -H "Authorization: Bearer $TB" -H 'Content-Type: application/json' \
  -d "{\"vehicleId\":\"$VEH\",\"type\":\"PASSENGER\",\"originCity\":\"Natal\",\"originState\":\"RN\",\"destinationCity\":\"Mossoro\",\"destinationState\":\"RN\",\"departureDate\":\"$(date -d '+2 days' +%Y-%m-%dT10:00:00)\",\"totalSeats\":3}" | jq -r '.id // "ERRO"'; }
cancelar() { code -X POST $GW/api/rides/$1/cancel -H "Authorization: Bearer $TB" -H "Content-Type: application/json" -d "{\"reason\":\"teste de isolamento\"}"; }
mensagem() { code -X POST $GW/chat/conversations/$CONV/messages -H "Authorization: Bearer $TA" -H 'Content-Type: application/json' -d "{\"text\":\"$1\"}"; }

echo; echo "== 1) tudo no ar"
ok "monolito: GET /api/me" "$(code -H "Authorization: Bearer $TA" $GW/api/me)"
R1=$(nova_carona); ok "monolito: publicar carona" "${R1:0:8}"
ok "chat: enviar mensagem" "$(mensagem 'oi, tudo no ar')"

echo; echo "== 2) derrubando a máquina do MONOLITO"
./separado.sh stop monolito >/dev/null 2>&1
ok "monolito: GET /api/me (esperado: erro)" "$(code -H "Authorization: Bearer $TA" $GW/api/me)"
ok "login novo da Ana (Keycloak)" "$( [ "$(tok ana)" != SEM_TOKEN ] && echo ok || echo FALHOU)"
ok "chat: enviar mensagem" "$(mensagem 'monolito fora, chat funcionando')"
ok "chat: listar conversas" "$(code -H "Authorization: Bearer $TA" $GW/chat/conversations)"
sleep 2; ok "fila do push (monolith.chat-messages.v2)" "$(fila monolith.chat-messages.v2)"

echo; echo "== 3) religando o MONOLITO"
./separado.sh start monolito >/dev/null 2>&1; espera_monolito; sleep 5
ok "monolito: GET /api/me" "$(code -H "Authorization: Bearer $TA" $GW/api/me)"
ok "fila do push depois de religar (esperado: 0)" "$(fila monolith.chat-messages.v2)"

echo; echo "== 4) derrubando a máquina do CHAT"
./separado.sh stop chat >/dev/null 2>&1
ok "chat: listar conversas (esperado: erro)" "$(code -H "Authorization: Bearer $TA" $GW/chat/conversations)"
ok "monolito: GET /api/me" "$(code -H "Authorization: Bearer $TA" $GW/api/me)"
R2=$(nova_carona); ok "monolito: publicar carona" "${R2:0:8}"
ok "monolito: cancelar carona (avisa o chat)" "$(cancelar $R1)"
ok "monolito: buscar caronas" "$(code -H "Authorization: Bearer $TA" "$GW/api/rides?originCity=Natal&destinationCity=Mossoro")"
sleep 2; ok "fila de caronas do chat (chat.ride-events)" "$(fila chat.ride-events)"

echo; echo "== 5) religando o CHAT"
./separado.sh start chat >/dev/null 2>&1; espera_chat; sleep 5
ok "chat: listar conversas" "$(code -H "Authorization: Bearer $TA" $GW/chat/conversations)"
ok "fila de caronas depois de religar (esperado: 0)" "$(fila chat.ride-events)"

echo; echo "== 6) derrubando o KEYCLOAK"
./separado.sh stop keycloak >/dev/null 2>&1
ok "login novo (esperado: falha)" "$( [ "$(tok ana)" != SEM_TOKEN ] && echo ok || echo 'falhou (esperado)')"
ok "Ana já logada: GET /api/me" "$(code -H "Authorization: Bearer $TA" $GW/api/me)"
ok "Ana já logada: chat, listar conversas" "$(code -H "Authorization: Bearer $TA" $GW/chat/conversations)"
ok "Ana já logada: enviar mensagem" "$(mensagem 'keycloak fora, sessão segue')"
./separado.sh start keycloak >/dev/null 2>&1

echo; echo "== 7) derrubando o KONG (a borda)"
./separado.sh stop kong >/dev/null 2>&1
ok "monolito pelo Kong (esperado: sem resposta)" "$(code -H "Authorization: Bearer $TA" $GW/api/me)"
ok "chat pelo Kong (esperado: sem resposta)" "$(code -H "Authorization: Bearer $TA" $GW/chat/conversations)"
./separado.sh start kong >/dev/null 2>&1
for i in $(seq 1 30); do [ "$(code $GW/actuator/health)" = 200 ] && break; sleep 3; done
ok "Kong religado: health" "$(code $GW/actuator/health)"

echo; echo "== limpeza: apagando os usuários de teste"
for i in $(seq 1 30); do [ "$(code $KC/realms/raiji)" = 200 ] && break; sleep 3; done
AD=$(adm); for e in sep-ana-$TS@example.invalid sep-beto-$TS@example.invalid; do id=$(curl -s "$KC/admin/realms/raiji/users?email=$e&exact=true" -H "Authorization: Bearer $AD" | jq -r '.[0].id'); ok "$e" "$(code -X DELETE $KC/admin/realms/raiji/users/$id -H "Authorization: Bearer $AD")"; done
