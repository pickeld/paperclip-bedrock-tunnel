# aws-cred-tunnel

Forward AWS credentials to remote Docker containers without ever storing secrets on the remote host.

## How It Works

```
Docker container (remote)
    │ AWS_CONTAINER_CREDENTIALS_FULL_URI=http://host-gateway:19999/
    ▼
Remote host (0.0.0.0:19999)
    │ SSH reverse tunnel (persistent, auto-reconnecting)
    ▼
Your Mac (127.0.0.1:19999)
    │ cred-proxy.py reads ~/.aws/credentials on every request
    ▼
AWS (Bedrock, S3, etc.)
```

**Zero credentials stored on the remote.** The container hits port 19999 which tunnels back to your Mac and serves fresh creds from `~/.aws/credentials` in real-time. When tokens rotate, the next request picks them up automatically.

## Quick Start

```bash
git clone https://github.com/pickeld/aws-cred-tunnel.git
cd aws-cred-tunnel
chmod +x install.sh
./install.sh 192.168.1.100 myuser
```

Arguments:
- `remote-host` — IP or hostname of the Docker host
- `remote-user` — SSH username (default: current user)
- `ssh-key-path` — Path to SSH key (default: `~/.ssh/id_ed25519`)

## What Gets Installed

| Component | Location | Purpose |
|-----------|----------|---------|
| Credential proxy | `~/.aws/cred-proxy.py` | Serves fresh creds from `~/.aws/credentials` |
| Proxy LaunchAgent | `~/Library/LaunchAgents/com.aws-cred-tunnel.proxy.plist` | Auto-starts proxy on login |
| SSH tunnel LaunchAgent | `~/Library/LaunchAgents/com.aws-cred-tunnel.ssh.plist` | Persistent reverse tunnel |

Both LaunchAgents are configured with `KeepAlive` — they auto-restart on failure.

## Docker Usage

In your `docker-compose.yml`:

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

Any AWS SDK running inside the container will automatically use the credential proxy via the standard container credential provider chain.

### Claude Code / Bedrock

For Claude Code with Bedrock, also set:

```yaml
environment:
  - CLAUDE_CODE_USE_BEDROCK=1
  - AWS_CONTAINER_CREDENTIALS_FULL_URI=http://host-gateway:19999/
  - AWS_REGION=us-east-1
```

## Configuration

Environment variables (set before running `install.sh` or edit the plist):

| Variable | Default | Description |
|----------|---------|-------------|
| `CRED_PROXY_PORT` | `19999` | Port for the proxy and tunnel |
| `AWS_PROFILE` | `default` | AWS profile to read from credentials file |
| `CRED_PROXY_BIND` | `127.0.0.1` | Local bind address for the proxy |

## Requirements

- macOS (uses launchd for process management)
- Python 3 (ships with macOS)
- SSH access to the remote host
- `GatewayPorts yes` in remote's sshd_config (installer handles this)

## Uninstall

```bash
./uninstall.sh
```

## Security Notes

- The proxy binds to `127.0.0.1` only — not exposed on your network
- The SSH tunnel uses `GatewayPorts` on the remote so Docker containers (on `172.17.0.1`) can reach port 19999
- Credentials are never written to disk on the remote — only served in-memory per request
- STS session tokens with expiry are handled correctly (UTC normalized for AWS SDK compatibility)

## Troubleshooting

```bash
# Check proxy
curl http://127.0.0.1:19999/

# Check tunnel from remote
ssh user@remote "curl http://127.0.0.1:19999/"

# Check from inside Docker container
docker exec container curl http://host-gateway:19999/

# Logs
cat /tmp/aws-cred-proxy.log
cat /tmp/aws-cred-tunnel-ssh.log
```

## License

MIT
