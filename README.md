# paperclip-bedrock-tunnel

Bedrock adapter for [Paperclip](https://github.com/paperclipai/paperclip) — forward AWS credentials to remote Docker containers without ever storing secrets on the remote host. Two-sided solution: **server** (credential proxy + SSH tunnel) and **client** (Paperclip agent adapter configuration).

## How It Works

```
┌─────────────────────────────────────────────────────────────────────┐
│ CLIENT (Remote Docker Host)                                         │
│                                                                     │
│  ┌─────────────────────────┐                                        │
│  │ Docker Container         │                                        │
│  │ (Paperclip / any app)    │                                        │
│  │                          │                                        │
│  │ AWS_CONTAINER_CREDS_URI  │                                        │
│  │ = http://host-gateway:   │                                        │
│  │        19999/            │                                        │
│  └──────────┬───────────────┘                                        │
│             │                                                        │
│             ▼                                                        │
│  host-gateway:19999 (Docker bridge → 0.0.0.0:19999)                 │
│             │                                                        │
│             │ SSH reverse tunnel (persistent, auto-reconnecting)      │
└─────────────┼────────────────────────────────────────────────────────┘
              │
              ▼
┌─────────────────────────────────────────────────────────────────────┐
│ SERVER (Your Mac / workstation)                                      │
│                                                                     │
│  127.0.0.1:19999 → cred-proxy.py                                   │
│             │                                                        │
│             │ Reads ~/.aws/credentials on every request               │
│             │ (fresh STS tokens, auto-rotation)                       │
│             ▼                                                        │
│         AWS APIs (Bedrock, S3, etc.)                                 │
└─────────────────────────────────────────────────────────────────────┘
```

**Zero credentials stored on the remote.** Tokens rotate automatically — no restarts needed anywhere.

## Quick Start

### Server Side (your Mac)

```bash
git clone https://github.com/pickeld/paperclip-bedrock-tunnel.git
cd paperclip-bedrock-tunnel/server
chmod +x install.sh
./install.sh <remote-host> [remote-user] [ssh-key-path]
```

This installs:
- Credential proxy (`~/.aws/cred-proxy.py`) — serves fresh AWS creds over HTTP
- SSH reverse tunnel — forwards port 19999 to the remote host
- Two launchd agents — auto-start on login, auto-restart on failure

### Client Side (remote Docker host)

```bash
# Verify the tunnel is working
cd paperclip-bedrock-tunnel/client
chmod +x healthcheck.sh
./healthcheck.sh [container-name]

# Configure Paperclip agents for Bedrock
chmod +x configure-paperclip.sh
./configure-paperclip.sh --docker --all --model us.anthropic.claude-opus-4-8
```

## Repository Structure

```
aws-cred-tunnel/
├── server/
│   ├── cred-proxy.py         # HTTP server that reads ~/.aws/credentials
│   ├── install.sh            # One-command server setup (proxy + tunnel + launchd)
│   └── uninstall.sh          # Clean teardown
├── client/
│   ├── configure-paperclip.sh      # Configure Paperclip agents for Bedrock
│   ├── docker-compose.example.yml  # Reference docker-compose with tunnel config
│   └── healthcheck.sh             # Verify tunnel connectivity end-to-end
├── README.md
└── LICENSE
```

## Server Side

The server runs on your workstation (where AWS credentials live).

### What Gets Installed

| Component | Location | Purpose |
|-----------|----------|---------|
| Credential proxy | `~/.aws/cred-proxy.py` | Serves fresh creds from `~/.aws/credentials` |
| Proxy LaunchAgent | `~/Library/LaunchAgents/com.aws-cred-tunnel.proxy.plist` | Auto-starts proxy |
| SSH tunnel LaunchAgent | `~/Library/LaunchAgents/com.aws-cred-tunnel.ssh.plist` | Persistent reverse tunnel |

### Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `CRED_PROXY_PORT` | `19999` | Port for the proxy and tunnel |
| `AWS_PROFILE` | `default` | AWS profile to serve |
| `CRED_PROXY_BIND` | `127.0.0.1` | Local bind address |

### Requirements

- macOS (uses launchd — see below for Linux alternative)
- Python 3 (ships with macOS)
- SSH access to the remote host
- `GatewayPorts yes` on remote sshd (installer handles this)

### Linux Server

On Linux, replace launchd with systemd. Create two unit files:

```ini
# ~/.config/systemd/user/aws-cred-proxy.service
[Unit]
Description=AWS Credential Proxy

[Service]
ExecStart=/usr/bin/python3 %h/.aws/cred-proxy.py
Restart=always
Environment=AWS_PROFILE=default
Environment=CRED_PROXY_PORT=19999

[Install]
WantedBy=default.target
```

```ini
# ~/.config/systemd/user/aws-cred-tunnel.service
[Unit]
Description=AWS Credential SSH Tunnel

[Service]
ExecStart=/usr/bin/ssh -i %h/.ssh/id_ed25519 -N -R 0.0.0.0:19999:127.0.0.1:19999 -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes user@remote-host
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
```

## Client Side

The client is the remote Docker host running your containers.

### Docker Compose

```yaml
services:
  app:
    image: your-app
    environment:
      - AWS_CONTAINER_CREDENTIALS_FULL_URI=http://host-gateway:19999/
      - AWS_REGION=us-east-1
    extra_hosts:
      - "host-gateway:host-gateway"
```

Any AWS SDK inside the container automatically uses the credential proxy via the standard container credential provider chain.

### Paperclip / Claude Code with Bedrock

Paperclip spawns Claude Code subprocesses that need Bedrock credentials. The env vars must be in the **agent's adapter_config** (not just the container env), because Paperclip builds a fresh subprocess env for each agent run.

```bash
# Configure all agents at once
./client/configure-paperclip.sh --docker --all --region us-east-1

# Or a specific agent
./client/configure-paperclip.sh --docker --agent-id <uuid> --model us.anthropic.claude-opus-4-8
```

This injects into each agent's `adapter_config.env`:
```json
{
  "CLAUDE_CODE_USE_BEDROCK": "1",
  "AWS_DEFAULT_REGION": "us-east-1",
  "AWS_REGION": "us-east-1",
  "AWS_CONTAINER_CREDENTIALS_FULL_URI": "http://host-gateway:19999/"
}
```

### Health Check

```bash
# Basic check (host-level + Docker bridge)
./client/healthcheck.sh

# Full check including inside a container
./client/healthcheck.sh paperclip-server-1
```

## Troubleshooting

```bash
# Server side
curl http://127.0.0.1:19999/              # Should return JSON credentials
cat /tmp/aws-cred-proxy.log               # Proxy logs
cat /tmp/aws-cred-tunnel-ssh.log          # Tunnel logs

# Client side (on remote)
curl http://127.0.0.1:19999/              # Should work via tunnel
curl http://172.17.0.1:19999/             # Docker bridge access
docker exec <container> curl http://host-gateway:19999/  # From inside container
```

### Common Issues

| Symptom | Cause | Fix |
|---------|-------|-----|
| `Connection refused` on remote:19999 | Tunnel not running | Check `launchctl list \| grep cred-tunnel` on server |
| Remote:19999 works but container can't reach it | GatewayPorts disabled | `sudo sed -i 's/#GatewayPorts.*/GatewayPorts yes/' /etc/ssh/sshd_config && sudo systemctl restart sshd` |
| `Could not load credentials from any providers` | Env vars not in agent config | Run `./client/configure-paperclip.sh --docker --all` |
| `Invocation of model ID X isn't supported` | Need inference profile prefix | Use `us.anthropic.claude-*` instead of `anthropic.claude-*` |
| Credentials expired | STS tokens rotated | Update `~/.aws/credentials` on server — proxy picks up automatically |

## Security

- Proxy binds to `127.0.0.1` only on the server — never exposed to your network
- SSH tunnel encrypted end-to-end
- Credentials never written to disk on the remote
- STS expiry is UTC-normalized for AWS SDK compatibility
- Remote only exposes port 19999 to Docker bridge network (`172.17.0.1`)

## License

MIT
