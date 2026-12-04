#!/usr/bin/env bash
# =============================================================================
# bootstrap-aws.sh — cria (e mantém) a infra AWS de um ambiente do Raiji.
#
# Três máquinas na mesma rede privada (VPC padrão):
#   borda     Caddy (entrada pública) + front + Kong + Keycloak + RabbitMQ — IP fixo (Elastic IP)
#   monolito  monolito + Postgres dele        — sem acesso da internet
#   chat      chat + Mongo dele               — sem acesso da internet
#
# Idempotente: rode de novo quando quiser (ex.: mudou o tipo de máquina no
# infra/aws/aws-config.env -> ele para, troca o tipo e religa).
#
#   ./scripts/aws/bootstrap-aws.sh --env dev
#
# Também roda no CloudShell da AWS (já vem com o aws cli e logado).
# No final, imprime o que cadastrar no GitHub de cada repositório.
# =============================================================================
set -euo pipefail

CONFIG_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/infra/aws/aws-config.env"
ENVIRONMENT="" CLI_REGION=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env) ENVIRONMENT="$2"; shift 2 ;;
    --region) CLI_REGION="$2"; shift 2 ;;
    --config) CONFIG_FILE="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "opção desconhecida: $1" >&2; exit 2 ;;
  esac
done
[[ "$ENVIRONMENT" =~ ^(dev|homolog)$ ]] || { echo "use --env dev|homolog" >&2; exit 2; }
# shellcheck source=/dev/null
[[ -f "$CONFIG_FILE" ]] && { set -a; . "$CONFIG_FILE"; set +a; }

SUFFIX="${ENVIRONMENT^^}"
REGION="${CLI_REGION:-${AWS_REGION:-us-east-2}}"
type_of() { local v="INSTANCE_TYPE_${1^^}_$SUFFIX"; echo "${!v:-t3.small}"; }
ami_var="AMI_$SUFFIX"; AMI="${!ami_var:-}"
MACHINES=(borda monolito chat)
REPOS=(raiji-app raiji-chat raiji-front)
KEY_NAME="raiji-$ENVIRONMENT-key"
KEY_FILE="$HOME/.ssh/raiji-$ENVIRONMENT-pem"
ROLE="raiji-ec2-$ENVIRONMENT"
SG_INTERNO="raiji-$ENVIRONMENT-interno"
SG_PUBLICO="raiji-$ENVIRONMENT-publico"
AWS=(aws --region "$REGION")
log() { echo "[bootstrap:$ENVIRONMENT] $*"; }

command -v aws >/dev/null || { echo "aws cli não encontrado (use o CloudShell ou instale o aws cli v2)" >&2; exit 1; }
"${AWS[@]}" sts get-caller-identity >/dev/null || { echo "sem credenciais da AWS (rode: aws login)" >&2; exit 1; }
log "região $REGION | borda $(type_of borda) | monolito $(type_of monolito) | chat $(type_of chat)"

# --- ECR: um repositório por aplicação, guardando só as 15 imagens mais novas ------
LIFECYCLE='{"rules":[{"rulePriority":1,"description":"guarda as 15 mais novas","selection":{"tagStatus":"any","countType":"imageCountMoreThan","countNumber":15},"action":{"type":"expire"}}]}'
for repo in "${REPOS[@]}"; do
  if ! "${AWS[@]}" ecr describe-repositories --repository-names "$repo" >/dev/null 2>&1; then
    "${AWS[@]}" ecr create-repository --repository-name "$repo" --image-scanning-configuration scanOnPush=true >/dev/null
    log "ECR $repo criado"
  fi
  "${AWS[@]}" ecr put-lifecycle-policy --repository-name "$repo" --lifecycle-policy-text "$LIFECYCLE" >/dev/null
done

# --- IAM: papel das máquinas (só baixar imagens do ECR) ------------------------------
if ! aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$ROLE" --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam create-instance-profile --instance-profile-name "$ROLE" >/dev/null
  aws iam add-role-to-instance-profile --instance-profile-name "$ROLE" --role-name "$ROLE"
  log "papel IAM $ROLE criado"
  sleep 10
fi
aws iam put-role-policy --role-name "$ROLE" --policy-name ecr-pull --policy-document "{
  \"Version\": \"2012-10-17\",
  \"Statement\": [
    {\"Effect\": \"Allow\", \"Action\": [\"ecr:GetAuthorizationToken\"], \"Resource\": \"*\"},
    {\"Effect\": \"Allow\", \"Action\": [\"ecr:BatchCheckLayerAvailability\", \"ecr:GetDownloadUrlForLayer\", \"ecr:BatchGetImage\"],
     \"Resource\": \"arn:aws:ecr:$REGION:*:repository/raiji-*\"}
  ]}"

# --- S3: fotos da CNH (privado; o monolito guarda só durante a verificação) ------------
# O nome leva o número da conta porque nomes de bucket são únicos no mundo todo.
# O deploy (deploy.yml) monta o mesmo nome, então não há variable para cadastrar.
ACCOUNT_ID="$("${AWS[@]}" sts get-caller-identity --query Account --output text)"
DOCS_BUCKET="raiji-$ENVIRONMENT-driver-docs-$ACCOUNT_ID"
if ! "${AWS[@]}" s3api head-bucket --bucket "$DOCS_BUCKET" >/dev/null 2>&1; then
  "${AWS[@]}" s3api create-bucket --bucket "$DOCS_BUCKET" \
    --create-bucket-configuration LocationConstraint="$REGION" >/dev/null
  log "bucket S3 $DOCS_BUCKET criado"
fi
"${AWS[@]}" s3api put-public-access-block --bucket "$DOCS_BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
# Rede de segurança: a foto é apagada na decisão; se algo falhar, some sozinha em 7 dias
"${AWS[@]}" s3api put-bucket-lifecycle-configuration --bucket "$DOCS_BUCKET" --lifecycle-configuration \
  '{"Rules":[{"ID":"apaga-fotos-antigas","Status":"Enabled","Filter":{},"Expiration":{"Days":7}}]}'
aws iam put-role-policy --role-name "$ROLE" --policy-name driver-docs --policy-document "{
  \"Version\": \"2012-10-17\",
  \"Statement\": [
    {\"Effect\": \"Allow\", \"Action\": [\"s3:PutObject\", \"s3:GetObject\", \"s3:DeleteObject\"],
     \"Resource\": \"arn:aws:s3:::$DOCS_BUCKET/*\"}
  ]}"

# --- S3: mídia do chat (fotos, áudios, documentos) -----------------------------------
# O S3 é só o "correio": cada aparelho baixa e guarda a sua cópia ao abrir a conversa.
# O chat para de dar links em 24 h; o S3 apaga no dia seguinte (a regra do S3 conta em dias).
# O app envia e baixa DIRETO do S3 (links assinados), por isso o CORS com os endereços do app.
MEDIA_BUCKET="raiji-$ENVIRONMENT-chat-media-$ACCOUNT_ID"
origins_var="CHAT_MEDIA_ORIGINS_$SUFFIX"
MEDIA_ORIGINS="${!origins_var:-http://localhost}"
if ! "${AWS[@]}" s3api head-bucket --bucket "$MEDIA_BUCKET" >/dev/null 2>&1; then
  "${AWS[@]}" s3api create-bucket --bucket "$MEDIA_BUCKET" \
    --create-bucket-configuration LocationConstraint="$REGION" >/dev/null
  log "bucket S3 $MEDIA_BUCKET criado"
fi
"${AWS[@]}" s3api put-public-access-block --bucket "$MEDIA_BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
"${AWS[@]}" s3api put-bucket-lifecycle-configuration --bucket "$MEDIA_BUCKET" --lifecycle-configuration \
  '{"Rules":[{"ID":"apaga-midia-do-chat","Status":"Enabled","Filter":{"Prefix":"conversations/"},
    "Expiration":{"Days":1},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":1}}]}'
origins_json="$(printf '%s' "$MEDIA_ORIGINS" | tr -d '[:space:]' | sed 's/,/","/g; s/^/"/; s/$/"/')"
"${AWS[@]}" s3api put-bucket-cors --bucket "$MEDIA_BUCKET" --cors-configuration "{
  \"CORSRules\": [{
    \"AllowedOrigins\": [$origins_json],
    \"AllowedMethods\": [\"GET\", \"HEAD\", \"POST\"],
    \"AllowedHeaders\": [\"*\"],
    \"ExposeHeaders\": [\"ETag\"],
    \"MaxAgeSeconds\": 3000
  }]}"
aws iam put-role-policy --role-name "$ROLE" --policy-name chat-media --policy-document "{
  \"Version\": \"2012-10-17\",
  \"Statement\": [
    {\"Effect\": \"Allow\", \"Action\": [\"s3:PutObject\", \"s3:GetObject\", \"s3:DeleteObject\"],
     \"Resource\": \"arn:aws:s3:::$MEDIA_BUCKET/*\"},
    {\"Effect\": \"Allow\", \"Action\": [\"s3:ListBucket\"], \"Resource\": \"arn:aws:s3:::$MEDIA_BUCKET\"}
  ]}"
log "mídia do chat: $MEDIA_BUCKET (CORS: $MEDIA_ORIGINS)"

# --- Rede: grupo interno (as três se falam) e grupo público (só a borda) ---------------
VPC_ID="$("${AWS[@]}" ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)"
[[ "$VPC_ID" != None ]] || { echo "a região não tem VPC padrão" >&2; exit 1; }
sg_id() { "${AWS[@]}" ec2 describe-security-groups --filters "Name=group-name,Values=$1" "Name=vpc-id,Values=$VPC_ID" \
  --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null; }
allow() { "${AWS[@]}" ec2 authorize-security-group-ingress --group-id "$1" "${@:2}" >/dev/null 2>&1 || true; }

SG_INT_ID="$(sg_id "$SG_INTERNO")"
if [[ -z "$SG_INT_ID" || "$SG_INT_ID" == None ]]; then
  SG_INT_ID="$("${AWS[@]}" ec2 create-security-group --group-name "$SG_INTERNO" --vpc-id "$VPC_ID" \
    --description "Raiji $ENVIRONMENT: trafego entre as maquinas" --query GroupId --output text)"
  log "grupo $SG_INTERNO criado"
fi
# Tudo liberado entre as máquinas do próprio grupo (Keycloak, RabbitMQ, monolito, chat, SSH pela borda)
allow "$SG_INT_ID" --ip-permissions "IpProtocol=-1,UserIdGroupPairs=[{GroupId=$SG_INT_ID}]"

SG_PUB_ID="$(sg_id "$SG_PUBLICO")"
if [[ -z "$SG_PUB_ID" || "$SG_PUB_ID" == None ]]; then
  SG_PUB_ID="$("${AWS[@]}" ec2 create-security-group --group-name "$SG_PUBLICO" --vpc-id "$VPC_ID" \
    --description "Raiji $ENVIRONMENT: entrada publica da borda" --query GroupId --output text)"
  log "grupo $SG_PUBLICO criado"
fi
for port in 22 80 443 8000; do allow "$SG_PUB_ID" --protocol tcp --port "$port" --cidr 0.0.0.0/0; done

# --- Chave SSH ----------------------------------------------------------------------
if ! "${AWS[@]}" ec2 describe-key-pairs --key-names "$KEY_NAME" >/dev/null 2>&1; then
  mkdir -p "$HOME/.ssh"
  "${AWS[@]}" ec2 create-key-pair --key-name "$KEY_NAME" --query KeyMaterial --output text > "$KEY_FILE"
  chmod 600 "$KEY_FILE"
  log "chave SSH criada em $KEY_FILE (guarde: a AWS não mostra de novo)"
fi

# --- Ubuntu 24.04 + Docker; 2 GB de swap evitam que a máquina trave sem memória ------
[[ -n "$AMI" ]] || AMI="$("${AWS[@]}" ssm get-parameters \
  --names /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id \
  --query 'Parameters[0].Value' --output text)"
USER_DATA='#!/bin/bash
set -euxo pipefail
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo "/swapfile none swap sw 0 0" >> /etc/fstab
apt-get update -y
apt-get install -y docker.io docker-compose-v2 curl jq
snap install aws-cli --classic
systemctl enable --now docker
usermod -aG docker ubuntu
mkdir -p /opt/raiji && chown -R ubuntu:ubuntu /opt/raiji'

instance_of() { "${AWS[@]}" ec2 describe-instances \
  --filters "Name=tag:RaijiEnv,Values=$ENVIRONMENT" "Name=tag:RaijiMachine,Values=$1" \
            "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text 2>/dev/null; }
field() { "${AWS[@]}" ec2 describe-instances --instance-ids "$1" --query "Reservations[0].Instances[0].$2" --output text; }

declare -A ID PRIV
for m in "${MACHINES[@]}"; do
  type="$(type_of "$m")"
  sgs=("$SG_INT_ID"); [[ "$m" == borda ]] && sgs+=("$SG_PUB_ID")
  id="$(instance_of "$m")"
  if [[ -z "$id" || "$id" == None ]]; then
    log "criando máquina $m ($type) ..."
    id="$("${AWS[@]}" ec2 run-instances --image-id "$AMI" --instance-type "$type" --key-name "$KEY_NAME" \
      --security-group-ids "${sgs[@]}" --iam-instance-profile Name="$ROLE" \
      --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=20,VolumeType=gp3}' \
      --metadata-options HttpTokens=required \
      --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=raiji-$ENVIRONMENT-$m},{Key=RaijiEnv,Value=$ENVIRONMENT},{Key=RaijiMachine,Value=$m}]" \
      --user-data "$USER_DATA" --query 'Instances[0].InstanceId' --output text)"
  else
    current="$(field "$id" InstanceType)"
    if [[ "$current" != "$type" ]]; then
      log "trocando $m de $current para $type (para, troca e religa) ..."
      "${AWS[@]}" ec2 stop-instances --instance-ids "$id" >/dev/null
      "${AWS[@]}" ec2 wait instance-stopped --instance-ids "$id"
      "${AWS[@]}" ec2 modify-instance-attribute --instance-id "$id" --instance-type "{\"Value\":\"$type\"}"
    fi
    [[ "$(field "$id" State.Name)" == stopped ]] && "${AWS[@]}" ec2 start-instances --instance-ids "$id" >/dev/null
    log "máquina $m já existe: $id"
  fi
  ID[$m]="$id"
done
"${AWS[@]}" ec2 wait instance-running --instance-ids "${ID[@]}"
for m in "${MACHINES[@]}"; do PRIV[$m]="$(field "${ID[$m]}" PrivateIpAddress)"; done

# --- IP público fixo para a borda (não muda ao desligar/religar) -----------------------
EIP_ALLOC="$("${AWS[@]}" ec2 describe-addresses --filters "Name=tag:RaijiEnv,Values=$ENVIRONMENT" \
  --query 'Addresses[0].AllocationId' --output text 2>/dev/null || true)"
if [[ -z "$EIP_ALLOC" || "$EIP_ALLOC" == None ]]; then
  EIP_ALLOC="$("${AWS[@]}" ec2 allocate-address --domain vpc \
    --tag-specifications "ResourceType=elastic-ip,Tags=[{Key=Name,Value=raiji-$ENVIRONMENT-borda},{Key=RaijiEnv,Value=$ENVIRONMENT}]" \
    --query AllocationId --output text)"
  log "IP fixo da borda reservado"
fi
"${AWS[@]}" ec2 associate-address --allocation-id "$EIP_ALLOC" --instance-id "${ID[borda]}" >/dev/null
BORDA_IP_PUBLICO="$("${AWS[@]}" ec2 describe-addresses --allocation-ids "$EIP_ALLOC" --query 'Addresses[0].PublicIp' --output text)"

cat <<FIM

==========================================================================
 Infra "$ENVIRONMENT" pronta na região $REGION
==========================================================================
 borda     ${ID[borda]}  público $BORDA_IP_PUBLICO  privado ${PRIV[borda]}
 monolito  ${ID[monolito]}  privado ${PRIV[monolito]}
 chat      ${ID[chat]}  privado ${PRIV[chat]}

 As máquinas novas levam ~3-5 min instalando o Docker.
 Teste: ssh -i $KEY_FILE ubuntu@$BORDA_IP_PUBLICO 'docker --version'

 Endereços (sem domínio, HTTP):  app  http://$BORDA_IP_PUBLICO
                                 API  http://$BORDA_IP_PUBLICO:8000

 ---- GitHub: Variables (Settings -> Secrets and variables -> Actions) ----
 Nos TRÊS repositórios (monolith, chat e front):
   AWS_EC2_HOST_$SUFFIX        = $BORDA_IP_PUBLICO
   PUBLIC_API_URL_$SUFFIX      = http://$BORDA_IP_PUBLICO:8000
 No monolith e no front:
   PUBLIC_FRONT_URL_$SUFFIX    = http://$BORDA_IP_PUBLICO
 No monolith e no chat:
   PRIVATE_IP_BORDA_$SUFFIX    = ${PRIV[borda]}
 No monolith:
   PRIVATE_IP_MONOLITO_$SUFFIX = ${PRIV[monolito]}
   PRIVATE_IP_CHAT_$SUFFIX     = ${PRIV[chat]}
 No chat:
   PRIVATE_IP_CHAT_$SUFFIX     = ${PRIV[chat]}

 Tabela completa: docs/DEPLOY.md

 ---- GitHub: Secrets (nos três repositórios) ----
   AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY  (usuário IAM do GitHub, docs/DEPLOY.md)
   Environment "$ENVIRONMENT" -> AWS_SSH_KEY_$SUFFIX = conteúdo de $KEY_FILE
 Só no monolith (Environment "$ENVIRONMENT"):
   DB_PASSWORD_$SUFFIX, KEYCLOAK_ADMIN_PASSWORD_$SUFFIX,
   KEYCLOAK_ADMIN_CLIENT_SECRET_$SUFFIX, STRIPE_API_KEY_$SUFFIX (opcional, sk_test_)
   INFO_SIMPLES_KEY_$SUFFIX (verificação da CNH; fotos no bucket $DOCS_BUCKET)
==========================================================================
FIM
