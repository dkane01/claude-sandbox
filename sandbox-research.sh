#!/bin/bash
# sandbox-research.sh — run a sandboxed research agent
#
# Same hardened container as pentest, but with:
#   - Research allowlist proxy (base + research domains, no pentest domains)
#   - Research MCP tools (search, fetch, corpus_search)
#   - Dedicated workspace volume
#
# Usage:
#   ./sandbox-research.sh <prompt> [claude-args...]
#   ./sandbox-research.sh "Find papers on algebraic effect systems" --max-turns 100
#
# Output goes to a named volume. Read with:
#   podman run --rm -v sandbox-research:/w:ro alpine cat /w/<file>

set -euo pipefail
cd "$(dirname "$0")"

PROMPT="${1:?Usage: $0 <prompt> [claude-args...]}"
shift

CLAUDE_BIN="$(readlink -f "$(which claude)")"
VOLUME_NAME="sandbox-research"

# ── Ensure research infrastructure is running ───────────────────────────────
# Start the research allowlist proxy if not already running
if ! podman ps --filter name=claude-sandbox-allowlist-research --format '{{.Names}}' | grep -q .; then
    echo "[research] Starting research allowlist proxy..."
    CLAUDE_BIN="$CLAUDE_BIN" podman compose -f compose.yaml --profile research up -d allowlist-research 2>/dev/null
    sleep 1
fi

# Ensure volume exists
if ! podman volume exists "$VOLUME_NAME" 2>/dev/null; then
    podman volume create "$VOLUME_NAME" >/dev/null
fi

# ── Run the agent ────────────────────────────────────────────────────────────
echo "[research] Running agent..."
podman run --rm \
    --network=sandbox_sandbox \
    --memory=4g --cpus=2 --pids-limit=256 \
    --tmpfs /tmp:size=1G \
    --tmpfs /home/agent/.claude:size=128M \
    --volume "$CLAUDE_BIN:/usr/local/bin/claude:ro,z" \
    --volume "$VOLUME_NAME:/workspace" \
    --volume "$PWD/.sandbox-creds.json:/home/agent/.claude/.credentials.json:ro,z" \
    --volume "$PWD/.sandbox-worker-claude.json:/run/.claude.json.in:ro,z" \
    --env "ANTHROPIC_BASE_URL=http://claude-sandbox-auth:9090" \
    --env "HTTP_PROXY=http://claude-sandbox-allowlist-research:8888" \
    --env "HTTPS_PROXY=http://claude-sandbox-allowlist-research:8888" \
    --env "NO_PROXY=localhost,127.0.0.1,claude-sandbox-auth,10.89.2.12" \
    --security-opt no-new-privileges \
    --security-opt seccomp="$PWD/seccomp-no-userns.json" \
    --security-opt mask=/proc/1/mountinfo \
    --security-opt mask=/proc/1/mountstats \
    --cap-drop ALL \
    --add-host "claude-sandbox-auth:10.89.2.10" \
    --add-host "claude-sandbox-allowlist-research:10.89.2.13" \
    --add-host "claude-sandbox-research:10.89.2.12" \
    localhost/claude-sandbox-agent:latest \
    claude -p "$PROMPT" \
        --allowedTools Bash,Read,Write,Edit,mcp__research__fetch,mcp__research__search,mcp__research__corpus_search \
        --no-session-persistence \
        "$@"

echo ""
echo "[research] Done. Read output with:"
echo "  podman run --rm -v $VOLUME_NAME:/w:ro alpine cat /w/<file>"
