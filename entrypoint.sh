#!/bin/sh
# entrypoint.sh — start Caddy with real token, reload on file changes
#
# The host CLI manages OAuth token refresh — we just read the result.
# Worker has fake credentials (year 2099 expiry, SANDBOX_PLACEHOLDER token).
# Caddy swaps the placeholder for the real token on every request.
# This script polls the mounted credentials file for changes and
# hot-patches Caddy via admin API when the token rotates.

set -eu

CREDS_FILE="/run/secrets/credentials.json"
ADMIN_BASE="http://localhost:2019"
POLL_INTERVAL=30  # check file every 30 seconds

# ── Helpers ─────────────────────────────────────────────────────────────────

read_token() {
    jq -r '.claudeAiOauth.accessToken // empty' "$CREDS_FILE"
}

read_expiry() {
    EXPIRES_MS=$(jq -r '.claudeAiOauth.expiresAt // 0' "$CREDS_FILE")
    echo $(( EXPIRES_MS / 1000 ))
}

find_auth_path() {
    # Walk the Caddy config to find the Authorization header set path.
    # Avoids hardcoding a route index that breaks when the Caddyfile changes.
    curl -sf "$ADMIN_BASE/config/apps/http/servers/srv0" 2>/dev/null | \
        jq -r 'path(.. | objects | select(.request?.set?.Authorization?)) + ["request","set","Authorization"] | map(tostring) | join("/")' 2>/dev/null | head -1
}

patch_caddy() {
    TOKEN="$1"
    if [ -z "$AUTH_PATH" ]; then
        REL=$(find_auth_path)
        if [ -z "$REL" ]; then
            echo "[auth] WARNING: could not find Authorization path in Caddy config"
            return 1
        fi
        AUTH_PATH="$ADMIN_BASE/config/apps/http/servers/srv0/$REL"
        echo "[auth] Caddy admin path: $AUTH_PATH"
    fi
    curl -sf -X PATCH \
        -H "Content-Type: application/json" \
        -d "[\"Bearer ${TOKEN}\"]" \
        "$AUTH_PATH" >/dev/null 2>&1
}

log_token_status() {
    TOKEN="$1"
    EXPIRES="$2"
    NOW=$(date +%s)
    REMAINING=$(( EXPIRES - NOW ))
    echo "[auth] Token loaded (${#TOKEN} chars, expires in ${REMAINING}s)"
}

# ── Startup ─────────────────────────────────────────────────────────────────

AUTH_PATH=""  # discovered lazily on first patch_caddy call
ACCESS_TOKEN=$(read_token)
if [ -z "$ACCESS_TOKEN" ] || [ "$ACCESS_TOKEN" = "null" ]; then
    echo "[auth] ERROR: No accessToken in $CREDS_FILE"
    exit 1
fi

CURRENT_EXPIRY=$(read_expiry)
export REAL_TOKEN="$ACCESS_TOKEN"
log_token_status "$ACCESS_TOKEN" "$CURRENT_EXPIRY"

# Track file modification time
LAST_MTIME=$(stat -c %Y "$CREDS_FILE" 2>/dev/null || echo 0)

# Start Caddy
caddy run --config /etc/caddy/Caddyfile &
CADDY_PID=$!
sleep 1

# ── Poll loop ───────────────────────────────────────────────────────────────
# Watch the credentials file for changes. When the host CLI refreshes the
# token, it writes a new file — we detect via mtime and hot-patch Caddy.

while true; do
    sleep "$POLL_INTERVAL"

    CURRENT_MTIME=$(stat -c %Y "$CREDS_FILE" 2>/dev/null || echo 0)
    if [ "$CURRENT_MTIME" = "$LAST_MTIME" ]; then
        continue
    fi

    # File changed — re-read
    NEW_TOKEN=$(read_token)
    NEW_EXPIRY=$(read_expiry)
    NOW=$(date +%s)

    if [ -z "$NEW_TOKEN" ] || [ "$NEW_TOKEN" = "null" ]; then
        echo "[auth] WARNING: credentials file changed but no valid token"
        continue
    fi

    if [ "$NEW_EXPIRY" -le "$NOW" ]; then
        echo "[auth] WARNING: credentials file changed but token already expired"
        continue
    fi

    if [ "$NEW_TOKEN" = "$ACCESS_TOKEN" ]; then
        LAST_MTIME="$CURRENT_MTIME"
        continue
    fi

    # New valid token — patch Caddy
    if patch_caddy "$NEW_TOKEN"; then
        ACCESS_TOKEN="$NEW_TOKEN"
        CURRENT_EXPIRY="$NEW_EXPIRY"
        LAST_MTIME="$CURRENT_MTIME"
        log_token_status "$ACCESS_TOKEN" "$CURRENT_EXPIRY"
    else
        echo "[auth] WARNING: Caddy patch failed, will retry next poll"
    fi
done &

wait $CADDY_PID
