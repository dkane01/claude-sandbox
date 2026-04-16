#!/bin/bash
# sandbox-run.sh — run a sandboxed Claude agent on a project
#
# The agent works on a copy inside a podman volume. Changes never touch
# the host filesystem directly — extract them explicitly with sandbox-diff.sh.
#
# Usage:
#   ./sandbox-run.sh <project-dir> <prompt> [claude-args...]
#   ./sandbox-run.sh ./my-project "Fix the login bug" --allowedTools Bash,Read,Edit
#
# The project is synced into a named volume on first run.
# Subsequent runs reuse the volume (agent builds on prior work).
# Use sandbox-diff.sh to review and extract changes.

set -euo pipefail
cd "$(dirname "$0")"

PROJECT_DIR="${1:?Usage: $0 <project-dir> <prompt> [claude-args...]}"
PROMPT="${2:?Usage: $0 <project-dir> <prompt> [claude-args...]}"
shift 2

PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
PROJECT_NAME="$(basename "$PROJECT_DIR")"
VOLUME_NAME="sandbox-${PROJECT_NAME}"
CLAUDE_BIN="$(readlink -f "$(which claude)")"

# ── Ensure volume exists and sync project into it ────────────────────────────
if ! podman volume exists "$VOLUME_NAME" 2>/dev/null; then
    echo "[sandbox] Creating volume: $VOLUME_NAME"
    podman volume create "$VOLUME_NAME" >/dev/null
fi

echo "[sandbox] Syncing $PROJECT_DIR → volume:$VOLUME_NAME"
podman run --rm \
    --volume "$PROJECT_DIR:/src:ro,z" \
    --volume "$VOLUME_NAME:/workspace" \
    docker.io/library/alpine:latest \
    sh -c 'cp -a /src/. /workspace/'

# ── Check for unexpected containers on the sandbox network ───────────────────
EXPECTED="claude-sandbox-auth claude-sandbox-allowlist"
NETWORK_CONTAINERS=$(podman ps --filter network=sandbox_sandbox --format '{{.Names}}' 2>/dev/null || true)
UNEXPECTED=""
for c in $NETWORK_CONTAINERS; do
    case " $EXPECTED " in
        *" $c "*) ;;
        *) UNEXPECTED="$UNEXPECTED $c" ;;
    esac
done
if [ -n "$UNEXPECTED" ]; then
    echo "[sandbox] WARNING: Unexpected containers on sandbox network:$UNEXPECTED"
fi

# ── Run the agent ────────────────────────────────────────────────────────────
echo "[sandbox] Running agent..."
podman run --rm \
    --network=sandbox_sandbox \
    --memory=4g --cpus=2 --pids-limit=256 \
    --tmpfs /tmp:size=1G \
    --tmpfs /home/agent/.claude:size=128M \
    --volume "$CLAUDE_BIN:/usr/local/bin/claude:ro,z" \
    --volume "$VOLUME_NAME:/workspace" \
    --volume "$PWD/.sandbox-creds.json:/home/agent/.claude/.credentials.json:ro,z" \
    --volume "$PWD/.sandbox-worker-claude.json:/run/.claude.json.in:ro,z" \
    --volume "$HOME/.claude/settings.json:/home/agent/.claude/settings.json:ro,z" \
    --security-opt no-new-privileges \
    --cap-drop ALL \
    claude-sandbox-agent \
    claude -p "$PROMPT" \
        --no-session-persistence \
        "$@"

echo ""
echo "[sandbox] Done. Review changes with:"
echo "  ./sandbox-diff.sh $PROJECT_DIR"
echo "  ./sandbox-apply.sh $PROJECT_DIR"
