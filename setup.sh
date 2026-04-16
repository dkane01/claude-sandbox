#!/bin/bash
# setup.sh — one-time setup for the sandboxed agent environment
#
# Usage: ./setup.sh

set -euo pipefail
cd "$(dirname "$0")"

CREDS_FILE="$HOME/.claude/.credentials.json"

if [ ! -f "$CREDS_FILE" ]; then
    echo "[setup] ERROR: $CREDS_FILE not found. Run 'claude auth login' first."
    exit 1
fi

if ! command -v jq &>/dev/null; then
    echo "[setup] ERROR: jq is required. Install with: sudo dnf install jq"
    exit 1
fi

# ── Generate fake credentials for worker ─────────────────────────────────────
echo "[setup] Generating fake credentials..."
# Fake token that "never expires" — worker never tries to refresh
jq '.claudeAiOauth.accessToken = "SANDBOX_PLACEHOLDER" | del(.claudeAiOauth.refreshToken) | .claudeAiOauth.expiresAt = 4102444800000' \
    "$CREDS_FILE" > .sandbox-creds.json
echo "[setup] Wrote .sandbox-creds.json"

# ── Create podman secrets (if not already present) ──────────────────────────
if ! podman secret exists s2-api-key 2>/dev/null; then
    echo "[setup] Creating placeholder S2 API key secret..."
    echo "" | podman secret create s2-api-key -
    echo "[setup] To use Semantic Scholar search, replace with a real key:"
    echo "  podman secret rm s2-api-key && podman secret create s2-api-key - <<< 'your-key'"
fi

# ── Build images ─────────────────────────────────────────────────────────────
echo "[setup] Building worker image..."
podman build -t claude-sandbox-agent -f Containerfile.worker .

echo "[setup] Building auth proxy image..."
podman build -t claude-sandbox-proxy -f Containerfile.auth-proxy .

echo "[setup] Building research server image..."
podman build -t claude-sandbox-research -f Containerfile.research-server .

# ── Start proxies ────────────────────────────────────────────────────────────
echo "[setup] Starting proxy services..."
CLAUDE_BIN="$(readlink -f "$(which claude)")" podman compose up -d

echo ""
echo "[setup] Done. Verify:"
podman ps --format '  {{.Names}}\t{{.Status}}' | grep claude-sandbox
