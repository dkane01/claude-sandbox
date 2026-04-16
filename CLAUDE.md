# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

A secure container harness ("claude-sandbox") for running `claude -p` agents in sandboxed Podman containers with no human in the loop. The worker container never holds real API credentials — an auth proxy injects the real OAuth token, and tinyproxy allowlist proxies control outbound network access.

## Architecture

Three proxy/service layers sit between the worker and the outside world:

- **auth-proxy** (10.89.2.10:9090): Caddy reverse proxy that injects the real OAuth token and forwards to `api.anthropic.com`. Token loaded from mounted credentials file at startup, hot-patched via Caddy admin API when the file changes (polled every 30s). Config: `Caddyfile`, `entrypoint.sh`.
- **allowlist-proxy** (10.89.2.11:8888): tinyproxy for pentest/general agents. Concatenates `allowlist.base.txt` + `allowlist.project.txt` at startup.
- **allowlist-research** (10.89.2.13:8888): Separate tinyproxy for research agents. Concatenates `allowlist.base.txt` + `allowlist.research.txt`. Profile-gated (`research`).
- **research MCP server** (10.89.2.12:8000): FastMCP server exposing `search`, `fetch`, `corpus_search` tools. Routes through allowlist proxy for web fetches, uses S2 API key from podman secret.
- **inference server** (10.89.4.10:11434): Ollama with Gemma 4 E4B on isolated `inference_net`. Only the research server bridges both networks. Profile-gated (`inference`).

Workers are on an internal-only Podman network (`sandbox`, 10.89.2.0/24) with `dns_enabled: false`. All container-to-container communication uses static IPs (aardvark-dns disabled due to CVE-2026-35406).

## Agent Types

Three agent scripts, same hardened container image:

- `sandbox-run.sh <project-dir> <prompt>` — General agent tasks, syncs project to volume
- `sandbox-pentest.sh <prompt>` — Security testing, no MCP tools, pentest allowlist
- `sandbox-research.sh <prompt>` — Literature research, MCP tools enabled, research allowlist

## Key Configuration Files

- `allowlist.base.txt` — Core domains (pypi, github, arxiv, S2 API, ar5iv)
- `allowlist.project.txt` — Pentest/security domains (NVD, MITRE, kernel docs)
- `allowlist.research.txt` — Academic publishers, Rust toolchain, docs
- `tinyproxy.conf` — Proxy settings; `FilterDefaultDeny Yes` means only allowlisted domains are reachable
- `.sandbox-creds.json` (generated) — Fake credentials with SANDBOX_PLACEHOLDER token
- `.sandbox-worker-claude.json` — MCP server config for worker (uses IP, not hostname)
- `seccomp-no-userns.json` — Custom seccomp profile blocking user namespace creation

## Important Implementation Details

- `claude -p` silently ignores `~/.claude.json` if not owned by the running user. Bind mounts come in as root. The `worker-entrypoint.sh` copies from `/run/.claude.json.in` to `~/.claude.json` so ownership is correct.
- All MCP URLs must use IPs (10.89.2.12), not hostnames — `dns_enabled: false` and Node.js does not reliably resolve from `/etc/hosts`.
- MCP tools must be explicitly listed in `--allowedTools` (e.g., `mcp__research__search`).
- The auth proxy discovers the Caddy admin API path dynamically via jq, not hardcoded route indices.
- Token refresh is via cron (`refresh-token.sh` every 10 min) which triggers `claude -p "ping"` when near expiry. The auth proxy polls the credentials file for changes.

## Common Commands

```bash
# First-time setup
./setup.sh

# Start/stop proxy services
podman compose up -d
podman compose down

# Start research infrastructure
podman compose --profile research up -d

# Start inference server (requires GPU)
podman compose --profile inference up -d

# Run agents
./sandbox-pentest.sh "Pentest the research MCP" --max-turns 50
./sandbox-research.sh "Find papers on dataflow" --max-turns 100
./sandbox-run.sh ./my-project "Fix the bug" --allowedTools Bash,Read,Edit

# Rebuild images
podman build -t claude-sandbox-agent -f Containerfile.worker .
podman build -t claude-sandbox-research -f Containerfile.research-server .
podman build -t claude-sandbox-proxy -f Containerfile.auth-proxy .

# Restart allowlist after editing domains
podman compose restart allowlist

# Read agent output
podman run --rm -v sandbox-pentest:/w:ro alpine cat /w/<file>
podman run --rm -v sandbox-research:/w:ro alpine cat /w/<file>
```

## Requirements

- Podman (rootless, 5.8+) with compose support
- `claude` CLI authenticated on the host
- SELinux: all volume mounts use `:z` for relabeling
- GPU (NVIDIA + CDI) for inference server (optional)
