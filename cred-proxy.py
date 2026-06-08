#!/usr/bin/env python3
"""
AWS Credential Proxy — serves fresh credentials from ~/.aws/credentials
over HTTP for use with AWS_CONTAINER_CREDENTIALS_FULL_URI.

The AWS SDK's container credential provider expects:
  {
    "AccessKeyId": "...",
    "SecretAccessKey": "...",
    "Token": "...",          # optional, for STS/assumed-role creds
    "Expiration": "..."      # optional ISO-8601
  }

Reads ~/.aws/credentials on every request — rotating/refreshing
STS tokens is picked up automatically without restarting.
"""

import configparser
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from datetime import datetime, timezone

CREDS_FILE = os.path.expanduser("~/.aws/credentials")
PROFILE = os.environ.get("AWS_PROFILE", "default")
PORT = int(os.environ.get("CRED_PROXY_PORT", "19999"))
BIND = os.environ.get("CRED_PROXY_BIND", "127.0.0.1")


def read_credentials():
    cfg = configparser.ConfigParser()
    cfg.read(CREDS_FILE)

    profile = PROFILE
    if profile not in cfg:
        sections = cfg.sections()
        if not sections:
            raise RuntimeError(f"No profiles found in {CREDS_FILE}")
        profile = sections[0]

    section = cfg[profile]
    creds = {
        "AccessKeyId": section.get("aws_access_key_id", ""),
        "SecretAccessKey": section.get("aws_secret_access_key", ""),
    }

    token = section.get("aws_session_token") or section.get("aws_security_token")
    if token:
        creds["Token"] = token

    expiry = section.get("x_security_token_expires")
    if expiry:
        try:
            dt = datetime.fromisoformat(expiry.strip())
            creds["Expiration"] = dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        except Exception:
            creds["Expiration"] = expiry

    return creds


class CredHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        if "400" in str(args) or "500" in str(args):
            sys.stderr.write(f"[cred-proxy] {fmt % args}\n")

    def do_GET(self):
        try:
            creds = read_credentials()
            body = json.dumps(creds).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except Exception as e:
            err = json.dumps({"error": str(e)}).encode()
            self.send_response(500)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(err)))
            self.end_headers()
            self.wfile.write(err)
            sys.stderr.write(f"[cred-proxy] ERROR: {e}\n")


if __name__ == "__main__":
    server = HTTPServer((BIND, PORT), CredHandler)
    sys.stdout.write(f"[cred-proxy] Serving AWS credentials on {BIND}:{PORT}\n")
    sys.stdout.write(f"[cred-proxy] Reading profile '{PROFILE}' from {CREDS_FILE}\n")
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        sys.stdout.write("\n[cred-proxy] Stopped.\n")
