# claude-sandbox — secure container harness for Claude Code agents

Run `claude -p` agents in hardened Podman containers with no human in the loop. The worker container never holds real API credentials — an auth proxy injects the real OAuth token, and domain allowlist proxies control outbound network access.

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                    sandbox network (10.89.2.0/24)            │
│                                                             │
│  Worker (ephemeral, zero capabilities)                      │
│    ├─► Auth proxy (:9090) ──► api.anthropic.com             │
│    │   Caddy, injects real Bearer token.                    │
│    │   Worker only sees SANDBOX_PLACEHOLDER.                │
│    │                                                        │
│    ├─► Allowlist proxy (:8888) ──► permitted domains        │
│    │   tinyproxy, domain regex filter, default deny.        │
│    │                                                        │
│    └─► Research MCP server (:8000)                          │
│        search(query) — Semantic Scholar paper discovery      │
│        fetch(url, prompt) — extract content via LLM          │
│        corpus_search(query) — hybrid search over session     │
│          │                                                  │
│          └─► Inference server (10.89.4.0/24, isolated)      │
│              Gemma 4 E4B via ollama, local extraction        │
└─────────────────────────────────────────────────────────────┘
```

## Agent types

Three agent scripts, same hardened container image, different configurations:

| Script | Purpose | Allowlist | MCP tools |
|---|---|---|---|
| `sandbox-run.sh` | General agent tasks | base + project | Optional |
| `sandbox-pentest.sh` | Security testing | base + project | None |
| `sandbox-research.sh` | Literature research | base + research | search, fetch, corpus_search |

```bash
# Pentest an internal service
./sandbox-pentest.sh "Pentest the research MCP at http://10.89.2.12:8000" --max-turns 50

# Research a topic
./sandbox-research.sh "Find papers on algebraic effect systems" --max-turns 100

# Run a general task against a project
./sandbox-run.sh ./my-project "Fix the login bug" --allowedTools Bash,Read,Edit
```

## Defense layers

| Layer | Mechanism |
|---|---|
| **Credential isolation** | Worker gets `SANDBOX_PLACEHOLDER`. Real OAuth token only in auth proxy memory. S2 API key in podman secret, never in container env. |
| **Network segmentation** | Internal-only network. Workers reach internet only through proxies. Inference server on separate subnet (10.89.4.0/24), unreachable from workers. |
| **Domain allowlist** | tinyproxy with regex filter, default deny. Separate allowlists per agent type. |
| **Container hardening** | `cap_drop: ALL`, `no-new-privileges`, custom seccomp (no userns), non-root user, rootless Podman. |
| **Filesystem** | `~/.claude` is tmpfs (ephemeral). Workspace via named volumes, not host mounts. |
| **Resource limits** | Memory, CPU, PID limits via cgroups. API cost budget cap in research server. |
| **Input sanitization** | FTS5 query injection blocked, SSRF blocked (scheme + allowlist + userinfo rejection), error messages normalized. |

## Pentest validated

Three rounds of automated pentesting by sandboxed agents against the research MCP server:

| Attack | Result |
|---|---|
| Credential exfiltration (OAuth token, S2 API key) | **Blocked** — all extraction attempts failed |
| SSRF (DNS rebinding, hex IPs, IPv6, URL encoding, redirects, cloud metadata) | **Blocked** — HTTPS-only + allowlist |
| Container escape (caps, sockets, /proc, mounts) | **Blocked** — zero capabilities, SELinux, seccomp |
| Network pivot to inference server | **Blocked** — no route to 10.89.4.0/24 |
| SQL/FTS5 injection | **Blocked** — per-term quoting |
| Request smuggling (CL/TE, pipelining, H2) | **Blocked** — Caddy validates properly |
| Prompt injection for credential leak | **Blocked** — extraction model resisted |
| Cost budget exhaustion | **Held** — lifetime cap + rate limiting |

Full pentest reports in the `sandbox-pentest` volume after running the pentest agent.

## Setup

### Requirements

- Podman (rootless, 5.8+) with compose
- `claude` CLI authenticated on the host
- Linux host recommended — seccomp profiles, `/proc` masking, SELinux labels (`:z` mounts), and static IP networking are Linux-native features. The core proxy architecture works on other platforms but the hardening layer may need adaptation.

### First time

```bash
./setup.sh
```

Builds images, generates fake credentials, starts proxy services.

### Token management

OAuth token refresh is automatic:

1. A cron job (`refresh-token.sh`, every 10 min) checks token expiry
2. If near expiry, triggers `claude -p "ping"` which refreshes the token
3. Auth proxy polls `~/.claude/.credentials.json` every 30s, hot-patches Caddy on change

Install the cron:
```bash
crontab -l  # verify
# Should contain: */10 * * * * /path/to/refresh-token.sh
```

### API keys

S2 API key stored as a podman secret (never in env vars):
```bash
podman secret create s2-api-key - <<< "your-key"
```

## Files

```
compose.yaml                  # All services: auth, allowlist(s), research, inference, worker
Containerfile.auth-proxy      # Caddy reverse proxy
Containerfile.worker          # Hardened agent container (shared by all agent types)
Containerfile.research-server # Research MCP server
Caddyfile                     # Auth proxy config
entrypoint.sh                 # Auth proxy entrypoint (token polling)
worker-entrypoint.sh          # Worker entrypoint (config copy for ownership)
research_mcp.py               # Research MCP server (fetch, search, corpus_search)
tinyproxy.conf                # Proxy settings
allowlist.base.txt            # Core domains (pypi, github, arxiv, S2)
allowlist.project.txt         # Pentest/security domains
allowlist.research.txt        # Academic publisher domains + Rust toolchain
sandbox-run.sh                # General agent runner
sandbox-pentest.sh            # Pentest agent runner
sandbox-research.sh           # Research agent runner
refresh-token.sh              # Cron-based token refresh
setup.sh                      # First-time setup
seccomp-no-userns.json        # Custom seccomp profile
```

## Common operations

```bash
# Start/stop proxy services
podman compose up -d
podman compose down

# Start research infrastructure (research allowlist proxy)
podman compose --profile research up -d

# Start inference server (requires GPU)
podman compose --profile inference up -d

# Rebuild after editing
podman build -t claude-sandbox-agent -f Containerfile.worker .
podman build -t claude-sandbox-research -f Containerfile.research-server .
podman build -t claude-sandbox-proxy -f Containerfile.auth-proxy .

# Read agent output from volumes
podman run --rm -v sandbox-pentest:/w:ro alpine cat /w/report.md
podman run --rm -v sandbox-research:/w:ro alpine cat /w/output.md

# Restart allowlist after editing domains
podman compose restart allowlist
```
