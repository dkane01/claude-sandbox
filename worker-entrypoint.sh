#!/bin/sh
# worker-entrypoint.sh — copy staged config files to user-owned paths
#
# claude -p silently ignores ~/.claude.json if not owned by the running
# user. Bind mounts come in as root. This copies from the staging path
# to the user's home so ownership is correct.

if [ -f /run/.claude.json.in ]; then
    cp /run/.claude.json.in "$HOME/.claude.json"
fi

exec "$@"
