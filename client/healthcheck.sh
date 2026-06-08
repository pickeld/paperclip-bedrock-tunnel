#!/bin/bash
set -euo pipefail

# Verify the credential tunnel is working end-to-end.
# Run this on the Docker host to confirm containers can reach credentials.

PROXY_PORT="${CRED_PROXY_PORT:-19999}"
CONTAINER="${1:-}"

echo "==> AWS Credential Tunnel Health Check"
echo ""

# 1. Check local port (host-level)
echo -n "[1/3] Host port ${PROXY_PORT}... "
RESP=$(curl -sf "http://127.0.0.1:${PROXY_PORT}/" 2>/dev/null)
if [[ -n "$RESP" ]]; then
  KEY_ID=$(echo "$RESP" | python3 -c "import sys,json; print(json.load(sys.stdin).get('AccessKeyId','')[:8])" 2>/dev/null || echo "")
  EXPIRY=$(echo "$RESP" | python3 -c "import sys,json; print(json.load(sys.stdin).get('Expiration','N/A'))" 2>/dev/null || echo "")
  echo "✓ (key: ${KEY_ID}..., expires: ${EXPIRY})"
else
  echo "✗ FAILED — proxy not responding"
  echo "  Check: is the SSH tunnel running? Is the remote proxy alive?"
  exit 1
fi

# 2. Check Docker bridge (172.17.0.1)
echo -n "[2/3] Docker bridge (172.17.0.1:${PROXY_PORT})... "
BRIDGE_RESP=$(curl -sf "http://172.17.0.1:${PROXY_PORT}/" 2>/dev/null)
if [[ -n "$BRIDGE_RESP" ]]; then
  echo "✓"
else
  echo "✗ FAILED — GatewayPorts may not be enabled"
  echo "  Fix: Set 'GatewayPorts yes' in /etc/ssh/sshd_config and restart sshd"
  exit 1
fi

# 3. Check from inside a container (if specified)
if [[ -n "$CONTAINER" ]]; then
  echo -n "[3/3] Inside container '${CONTAINER}'... "
  CONTAINER_RESP=$(docker exec "$CONTAINER" sh -c "curl -sf http://host-gateway:${PROXY_PORT}/ 2>/dev/null || wget -qO- http://host-gateway:${PROXY_PORT}/ 2>/dev/null" || echo "")
  if [[ -n "$CONTAINER_RESP" ]]; then
    echo "✓"
  else
    echo "✗ FAILED — container can't reach host-gateway:${PROXY_PORT}"
    echo "  Check: does the container have 'extra_hosts: host-gateway:host-gateway'?"
    exit 1
  fi
else
  echo "[3/3] Container check skipped (pass container name as argument)"
fi

echo ""
echo "==> All checks passed. Tunnel is healthy."
