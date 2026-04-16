#!/bin/sh
# refresh-token.sh — refresh Claude OAuth token if near expiry
#
# Checks ~/.claude/.credentials.json expiry. If token expires within
# 30 minutes, runs a minimal `claude -p` call which triggers the CLI's
# internal token refresh. The sandbox auth proxy polls the credentials
# file and picks up changes automatically.
#
# Intended to run via cron every 10 minutes:
#   */10 * * * * /path/to/refresh-token.sh

CREDS="$HOME/.claude/.credentials.json"
MARGIN=1800  # refresh when <30 minutes remain
CLAUDE_BIN="${CLAUDE_BIN:-$HOME/.local/bin/claude}"

if [ ! -f "$CREDS" ]; then
    exit 0
fi

EXPIRES_MS=$(jq -r '.claudeAiOauth.expiresAt // 0' "$CREDS")
EXPIRES=$(( EXPIRES_MS / 1000 ))
NOW=$(date +%s)
REMAINING=$(( EXPIRES - NOW ))

if [ "$REMAINING" -lt "$MARGIN" ]; then
    "$CLAUDE_BIN" -p "ping" --max-turns 1 --no-session-persistence --output-format text > /dev/null 2>&1
fi
