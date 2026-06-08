#!/bin/bash
set -euo pipefail

# aws-cred-tunnel installer
# Sets up the credential proxy + SSH reverse tunnel on macOS

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROXY_PORT="${CRED_PROXY_PORT:-19999}"
REMOTE_HOST="${1:-}"
REMOTE_USER="${2:-$(whoami)}"
SSH_KEY="${3:-$HOME/.ssh/id_ed25519}"

if [[ -z "$REMOTE_HOST" ]]; then
  echo "Usage: $0 <remote-host> [remote-user] [ssh-key-path]"
  echo ""
  echo "  remote-host   IP or hostname of the Docker host"
  echo "  remote-user   SSH username (default: current user)"
  echo "  ssh-key-path  Path to SSH private key (default: ~/.ssh/id_ed25519)"
  echo ""
  echo "Environment variables:"
  echo "  CRED_PROXY_PORT  Port for the credential proxy (default: 19999)"
  echo "  AWS_PROFILE      AWS profile to serve (default: default)"
  exit 1
fi

echo "==> Installing aws-cred-tunnel"
echo "    Remote: ${REMOTE_USER}@${REMOTE_HOST}"
echo "    Port:   ${PROXY_PORT}"
echo "    Key:    ${SSH_KEY}"
echo ""

# 1. Install proxy script
PROXY_DEST="$HOME/.aws/cred-proxy.py"
cp "$SCRIPT_DIR/cred-proxy.py" "$PROXY_DEST"
chmod +x "$PROXY_DEST"
echo "[✓] Installed proxy to $PROXY_DEST"

# 2. Generate SSH key if missing
if [[ ! -f "$SSH_KEY" ]]; then
  echo "[…] Generating SSH key at $SSH_KEY"
  ssh-keygen -t ed25519 -f "$SSH_KEY" -N "" -q
  echo "[✓] Generated SSH key"
fi

# 3. Copy SSH key to remote (if not already authorized)
echo "[…] Ensuring SSH key is authorized on remote"
if ! ssh -i "$SSH_KEY" -o BatchMode=yes -o ConnectTimeout=5 "${REMOTE_USER}@${REMOTE_HOST}" true 2>/dev/null; then
  echo "    Key not yet authorized. Copying (will prompt for password)..."
  ssh-copy-id -i "$SSH_KEY" "${REMOTE_USER}@${REMOTE_HOST}"
fi
echo "[✓] SSH key authorized"

# 4. Enable GatewayPorts on remote sshd (required for Docker container access)
echo "[…] Checking GatewayPorts on remote sshd"
GATEWAY_PORTS=$(ssh -i "$SSH_KEY" "${REMOTE_USER}@${REMOTE_HOST}" "grep -c '^GatewayPorts yes' /etc/ssh/sshd_config 2>/dev/null || echo 0")
if [[ "$GATEWAY_PORTS" == "0" ]]; then
  echo "    GatewayPorts not enabled. Attempting to enable (may require sudo password)..."
  ssh -i "$SSH_KEY" -t "${REMOTE_USER}@${REMOTE_HOST}" \
    "sudo sed -i 's/^#\\?GatewayPorts.*/GatewayPorts yes/' /etc/ssh/sshd_config && sudo systemctl restart sshd"
  echo "[✓] GatewayPorts enabled and sshd restarted"
else
  echo "[✓] GatewayPorts already enabled"
fi

# 5. Install launchd plist for credential proxy
PROXY_PLIST="$HOME/Library/LaunchAgents/com.aws-cred-tunnel.proxy.plist"
cat > "$PROXY_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.aws-cred-tunnel.proxy</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/python3</string>
        <string>${PROXY_DEST}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/tmp/aws-cred-proxy.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/aws-cred-proxy.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>AWS_PROFILE</key>
        <string>${AWS_PROFILE:-default}</string>
        <key>CRED_PROXY_PORT</key>
        <string>${PROXY_PORT}</string>
        <key>CRED_PROXY_BIND</key>
        <string>127.0.0.1</string>
    </dict>
</dict>
</plist>
EOF
echo "[✓] Installed proxy plist to $PROXY_PLIST"

# 6. Install launchd plist for SSH reverse tunnel
TUNNEL_PLIST="$HOME/Library/LaunchAgents/com.aws-cred-tunnel.ssh.plist"
cat > "$TUNNEL_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.aws-cred-tunnel.ssh</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/ssh</string>
        <string>-i</string>
        <string>${SSH_KEY}</string>
        <string>-N</string>
        <string>-R</string>
        <string>0.0.0.0:${PROXY_PORT}:127.0.0.1:${PROXY_PORT}</string>
        <string>-o</string>
        <string>ServerAliveInterval=30</string>
        <string>-o</string>
        <string>ServerAliveCountMax=3</string>
        <string>-o</string>
        <string>StrictHostKeyChecking=no</string>
        <string>-o</string>
        <string>ExitOnForwardFailure=yes</string>
        <string>${REMOTE_USER}@${REMOTE_HOST}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/tmp/aws-cred-tunnel-ssh.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/aws-cred-tunnel-ssh.log</string>
    <key>ThrottleInterval</key>
    <integer>10</integer>
</dict>
</plist>
EOF
echo "[✓] Installed tunnel plist to $TUNNEL_PLIST"

# 7. Load the agents
launchctl unload "$PROXY_PLIST" 2>/dev/null || true
launchctl load "$PROXY_PLIST"
echo "[✓] Loaded proxy agent"

launchctl unload "$TUNNEL_PLIST" 2>/dev/null || true
launchctl load "$TUNNEL_PLIST"
echo "[✓] Loaded SSH tunnel agent"

# 8. Wait and verify
sleep 2
echo ""
echo "==> Verifying..."

if curl -sf "http://127.0.0.1:${PROXY_PORT}/" >/dev/null 2>&1; then
  echo "[✓] Local proxy responding on port ${PROXY_PORT}"
else
  echo "[✗] Local proxy not responding — check /tmp/aws-cred-proxy.log"
  exit 1
fi

sleep 2
REMOTE_CHECK=$(ssh -i "$SSH_KEY" "${REMOTE_USER}@${REMOTE_HOST}" "curl -sf http://127.0.0.1:${PROXY_PORT}/ 2>/dev/null | head -c 20" || echo "FAIL")
if [[ "$REMOTE_CHECK" != "FAIL" && -n "$REMOTE_CHECK" ]]; then
  echo "[✓] Remote tunnel working — port ${PROXY_PORT} reachable on ${REMOTE_HOST}"
else
  echo "[✗] Remote tunnel not working — check /tmp/aws-cred-tunnel-ssh.log"
  exit 1
fi

echo ""
echo "==> Done! Your Docker containers can now use:"
echo ""
echo "    AWS_CONTAINER_CREDENTIALS_FULL_URI=http://host-gateway:${PROXY_PORT}/"
echo ""
echo "    Add to docker-compose.yml:"
echo "      environment:"
echo "        - AWS_CONTAINER_CREDENTIALS_FULL_URI=http://host-gateway:${PROXY_PORT}/"
echo "      extra_hosts:"
echo "        - \"host-gateway:host-gateway\""
