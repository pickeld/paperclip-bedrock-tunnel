#!/bin/bash
set -euo pipefail

# Configure a Paperclip agent to use Bedrock via the credential tunnel.
# Run this on the Docker host (or anywhere with psql access to the Paperclip DB).

PROXY_PORT="${CRED_PROXY_PORT:-19999}"
DB_HOST="${PAPERCLIP_DB_HOST:-localhost}"
DB_PORT="${PAPERCLIP_DB_PORT:-5432}"
DB_USER="${PAPERCLIP_DB_USER:-paperclip}"
DB_NAME="${PAPERCLIP_DB_NAME:-paperclip}"
DB_PASS="${PAPERCLIP_DB_PASS:-paperclip}"
AWS_REGION="${AWS_REGION:-us-east-1}"
MODEL="${BEDROCK_MODEL:-us.anthropic.claude-sonnet-4-6}"

usage() {
  echo "Usage: $0 [options]"
  echo ""
  echo "Configure Paperclip agents to use Bedrock via the credential tunnel."
  echo ""
  echo "Options:"
  echo "  --agent-id ID       Configure a specific agent by UUID"
  echo "  --all               Configure ALL agents"
  echo "  --model MODEL       Bedrock model ID (default: $MODEL)"
  echo "  --region REGION     AWS region (default: $AWS_REGION)"
  echo "  --port PORT         Credential proxy port (default: $PROXY_PORT)"
  echo "  --list              List all agents"
  echo "  --docker            Run psql via docker exec (auto-detects container)"
  echo "  -h, --help          Show this help"
  echo ""
  echo "Environment variables:"
  echo "  PAPERCLIP_DB_HOST   Database host (default: localhost)"
  echo "  PAPERCLIP_DB_PORT   Database port (default: 5432)"
  echo "  PAPERCLIP_DB_USER   Database user (default: paperclip)"
  echo "  PAPERCLIP_DB_NAME   Database name (default: paperclip)"
  echo "  PAPERCLIP_DB_PASS   Database password (default: paperclip)"
  echo "  BEDROCK_MODEL       Default model (default: us.anthropic.claude-sonnet-4-6)"
  echo "  AWS_REGION          AWS region (default: us-east-1)"
  exit 0
}

AGENT_ID=""
ALL=false
LIST=false
USE_DOCKER=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --agent-id) AGENT_ID="$2"; shift 2 ;;
    --all) ALL=true; shift ;;
    --model) MODEL="$2"; shift 2 ;;
    --region) AWS_REGION="$2"; shift 2 ;;
    --port) PROXY_PORT="$2"; shift 2 ;;
    --list) LIST=true; shift ;;
    --docker) USE_DOCKER=true; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

run_sql() {
  local sql="$1"
  if [[ "$USE_DOCKER" == "true" ]]; then
    local container
    container=$(docker ps --filter "name=paperclip" --filter "name=db" --format '{{.Names}}' | grep -i db | head -1)
    if [[ -z "$container" ]]; then
      container=$(docker ps --filter "ancestor=postgres" --format '{{.Names}}' | head -1)
    fi
    if [[ -z "$container" ]]; then
      echo "Error: Could not find Paperclip database container"
      exit 1
    fi
    docker exec "$container" psql -U "$DB_USER" -d "$DB_NAME" -t -A -c "$sql"
  else
    PGPASSWORD="$DB_PASS" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -t -A -c "$sql"
  fi
}

if [[ "$LIST" == "true" ]]; then
  echo "Agents in Paperclip:"
  echo ""
  run_sql "SELECT id, name, adapter_type, adapter_config->>'model' as model, status FROM agents ORDER BY created_at;" | \
    column -t -s '|'
  exit 0
fi

if [[ -z "$AGENT_ID" && "$ALL" == "false" ]]; then
  echo "Error: Specify --agent-id UUID or --all"
  echo "Use --list to see available agents"
  exit 1
fi

ENV_JSON=$(cat <<EOF
{
  "CLAUDE_CODE_USE_BEDROCK": "1",
  "AWS_DEFAULT_REGION": "${AWS_REGION}",
  "AWS_REGION": "${AWS_REGION}",
  "AWS_CONTAINER_CREDENTIALS_FULL_URI": "http://host-gateway:${PROXY_PORT}/"
}
EOF
)

if [[ "$ALL" == "true" ]]; then
  WHERE="TRUE"
else
  WHERE="id = '${AGENT_ID}'"
fi

# Update adapter_config to include env block
RESULT=$(run_sql "
  UPDATE agents
  SET adapter_config = adapter_config || jsonb_build_object('env', '${ENV_JSON}'::jsonb)
  WHERE ${WHERE}
  RETURNING name, adapter_config->>'model' as model;
")

if [[ -z "$RESULT" ]]; then
  echo "Error: No agents matched"
  exit 1
fi

echo "Updated agents with Bedrock credential tunnel config:"
echo ""
echo "$RESULT" | while IFS='|' read -r name model; do
  echo "  ✓ ${name} (model: ${model:-<not set>})"
done
echo ""
echo "Env injected into adapter_config:"
echo "  CLAUDE_CODE_USE_BEDROCK=1"
echo "  AWS_REGION=${AWS_REGION}"
echo "  AWS_CONTAINER_CREDENTIALS_FULL_URI=http://host-gateway:${PROXY_PORT}/"
