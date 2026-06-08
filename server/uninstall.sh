#!/bin/bash
set -euo pipefail

# Uninstall aws-cred-tunnel

echo "==> Uninstalling aws-cred-tunnel"

PROXY_PLIST="$HOME/Library/LaunchAgents/com.aws-cred-tunnel.proxy.plist"
TUNNEL_PLIST="$HOME/Library/LaunchAgents/com.aws-cred-tunnel.ssh.plist"

if [[ -f "$PROXY_PLIST" ]]; then
  launchctl unload "$PROXY_PLIST" 2>/dev/null || true
  rm -f "$PROXY_PLIST"
  echo "[✓] Removed proxy agent"
fi

if [[ -f "$TUNNEL_PLIST" ]]; then
  launchctl unload "$TUNNEL_PLIST" 2>/dev/null || true
  rm -f "$TUNNEL_PLIST"
  echo "[✓] Removed SSH tunnel agent"
fi

rm -f "$HOME/.aws/cred-proxy.py"
echo "[✓] Removed proxy script"

echo ""
echo "==> Uninstalled. Tunnel and proxy stopped."
echo "    Note: SSH key and GatewayPorts config on remote were left intact."
