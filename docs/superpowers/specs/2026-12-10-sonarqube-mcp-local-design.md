# Local SonarQube + MCP server for agentic CLIs — design

Date: 2026-12-10
Status: plan revised; awaiting plan approval (nothing built)

## Intent

Stand up a self-hosted SonarQube Community Build and the official SonarQube
MCP server on this machine, so OpenCode CLI agents can query code quality,
issues, security hotspots and quality gates for local projects. Phase 1 is
OpenCode only; the MCP server runs as a network service so Claude Code,
Antigravity or anything else speaking Streamable HTTP can reuse it later.

## Why now

The user wants agent-driven vulnerability/code-quality review against a real
SonarQube instance, not SonarCloud. Keeping everything in Docker avoids
installing a JDK, scanner and server on the host, and makes teardown a single
command.

## Goals

- One `make up` brings up Postgres, SonarQube Community Build and the MCP
  server, and works again idempotently on the second run.
- The MCP server is **read-only by default**; enabling writes is an explicit
  opt-in.
- The MCP server and scanner use a **dedicated non-admin user** with only
  Browse and Execute Analysis; the admin account is used only for
  provisioning.
- Secrets live in a `chmod 600`, gitignored `.env` and are passed through
  stdin or environment, never as command arguments, and never printed.
- OpenCode's global config gains a `sonarqube` remote MCP entry without
  disturbing existing entries or comments.
- A bundled demo produces real issues **and security findings** (weak hashing,
  disabled TLS verification) detectable by Community Build, plus deterministic
  quality issues.
- `make scan DIR=…` lets the user analyse any other local repository.

## Non-goals

- SonarQube Cloud, HTTPS/TLS, OAuth, LDAP, multi-user auth, remote/LAN
  exposure.
- Branch/PR analysis, dependency risks, agentic readiness (paid editions).
- Claude Code, Antigravity or other client configs (documented as a later
  phase only).
- CI/CD integration, backups, upgrades of the SonarQube database.

## Constraints

- macOS arm64, Docker 29 + Compose v5 (verified).
- SonarQube Server/Community Build ≥ 25.1 is required by the MCP server;
  current Community Build is 26.12.
- MCP connection to SonarQube Server requires a **USER** token.
- MCP server 1.34.0 exposes Streamable HTTP at `/mcp`, with `/health` and
  `/info`.
- Any generated password has upper, lower, digit and special characters and
  is at least 12 characters long (`Aa1!` + 24 hex, 28 chars).
- Secrets must not appear in process arguments: no `curl -u`, no
  `-Dsonar.token`, no `-d password=…` on a command line. API auth and
  password fields go through a curl config on stdin; the scanner gets
  `SONAR_TOKEN` via environment.
- Compose env precedence: a shell `SONARQUBE_TOKEN` overrides `.env`. Every
  compose invocation that starts `mcp` must pass the `.env` value explicitly.
- Token names always start with `opencode-mcp-`. Only names with that prefix
  may be revoked. Never revoke any other token.
- `make verify` fails if the demo project has no security finding and waits
  for the latest CE activity to reach `SUCCESS` (≤120 s).
- `make down` keeps data. `make reset` deletes data and only proceeds after
  an explicit `y`.

## Decisions (user's)

1. Community Build + PostgreSQL, named volumes
   (`postgresql:/var/lib/postgresql/data`).
2. MCP over Streamable HTTP as a compose service.
3. OpenCode entry in global `~/.config/opencode/opencode.json`.
4. Bundled demo scanned by the official scanner.
5. Read-only MCP by default (`SONARQUBE_READ_ONLY=true`).
6. `.env` is 0600 and gitignored; secrets never printed.
7. Rotation revokes only `opencode-mcp-*` tokens.
8. Privileged `vm.max_map_count` fix is confirmation-gated, skipped when
   already sufficient, only ever raises (never lowers), and explains that it
   lasts until Docker Desktop restarts.
9. Demo security findings: weak hashing (`python:S4790`) and disabled TLS
   verification (`python:S4830`) — hotspots, no taint analysis needed.
10. Loopback-only ports in the 2500-2600 range, same number on host and
    in the container: SonarQube 2500, MCP 2501. Postgres listens on 2502
    inside the compose network and is not published to the host.
11. `TELEMETRY_DISABLED=true`.
12. `make down` keeps data; `make reset` asks first.
13. Dedicated non-admin `mcp-agent` user for the MCP and scanner token,
    granted only Browse and Execute Analysis.
14. No secrets as command arguments; curl config via stdin, `SONAR_TOKEN`
    env for the scanner.
15. `make verify` respects the write-mode opt-in.
16. `make token-env` prints the export *command* for the user to run, not
    the token value.

## Decisions (mine, flagging so they can be overridden)

- **No custom Dockerfile.** The official images already set `STORAGE_PATH`
  and container flags; nothing to build.
- **Pinned, verified tags** (Docker Hub 200 + arm64 manifests):
  `sonarqube:26.12.0.136340-community`,
  `sonarsource/sonarqube-mcp:1.34.0.5518`,
  `sonarsource/sonar-scanner-cli:12.5`, `postgres:17`, `alpine:3`.
  PostgreSQL 15–18 supported, so 17 is in range.
- **Admin account is provisioning-only**: bootstrap and `scan` use it to
  create projects and grant Browse; the MCP container and scanner never see
  it.
- **Project provisioning stays with admin** because `mcp-agent` has no
  Create Projects permission; `scan` derives/reads the project key, asks
  admin to create + grant Browse, then runs the scanner with the agent token.
- **Port mechanics**: `SONAR_WEB_PORT=2500`, `SONARQUBE_HTTP_PORT=2501`,
  `PGPORT=2502` (covers the server, first-run init and `pg_isready`).
- **Reduced toolset**: `projects,issues,security-hotspots,quality-gates,
  measures,analysis,rules`; write tools are absent in read-only mode.
  HTTP-mode tradeoff: no workspace mount, so snippet analysis takes
  `fileContent`.
- **Bootstrap aborts with manual steps** if default admin credentials are
  refused by the API.

## Shape

```
OpenCode (global config)
  └─ HTTP + Bearer (mcp-agent token) → 127.0.0.1:2501/mcp → sonarqube-mcp
                                                             │ SONARQUBE_URL=http://sonarqube:2500
                                                             ▼
                                              sonarqube:2500 ← browser/curl
                                                             │ jdbc
                                                             ▼
                                              postgres:17 (volume /var/lib/postgresql/data)
```

`mcp-agent` holds global Execute Analysis + project Browse on provisioned
projects. Admin exists only in `.env` for bootstrap/scan provisioning.

### Files

| File | Purpose |
| --- | --- |
| `docker-compose.yml` | db, sonarqube, mcp (read-only default, token from compose env, loopback ports) |
| `.env.example`, `.gitignore` | documented keys; ignore `.env`, `.env.bak`, scanner scratch |
| `Makefile` | `up`, `down`, `reset`, `logs`, `status`, `open`, `demo`, `scan`, `opencode`, `generate-token`, `token-env`, `verify`, `test` |
| `scripts/sysctl.sh` | read value, skip when OK, confirm, raise-only fix, persistence note |
| `scripts/sonar.sh` | `bootstrap`, `rotate`, `get`, `ensure-project`, `ensure-user`; curl-config-on-stdin API helper |
| `scripts/scan.sh` | provision (admin) + scan (`SONAR_TOKEN` env, read-only mount, `/tmp` scratch) |
| `scripts/verify.sh` | status, MCP handshake, write-mode-aware tool assertion, authenticated call, CE wait, issues **and** hotspots |
| `scripts/opencode.sh` | fail-loud, comment-preserving, idempotent global config patch |
| `sample/app.py` | deterministic issues + weak hashing + disabled TLS verification |
| `tests/` | compose, hygiene, sysctl (docker stub), secrets-argv, opencode fixture checks |
| `README.md` | runbook, permissions, rotation, write opt-in, limits, troubleshooting |

### Startup (`make up`)

0. `scripts/sysctl.sh`: skip when ≥ 524288; otherwise prompt, then a
   privileged `nsenter` helper (raises only). Lost on Docker Desktop restart;
   re-applied next `make up`.
1. `docker compose up -d db sonarqube`.
2. `scripts/sonar.sh bootstrap`: wait for `UP`; ensure strong admin password;
   create `mcp-agent` with a strong password; grant Execute Analysis + project
   Browse; ensure demo project; generate/validate the agent token; write
   `.env` (0600).
3. Start `mcp` with `SONARQUBE_TOKEN` read explicitly from `.env` (shell
   variable cannot override it); wait for `/health`.
4. `make opencode` (manual).
5. `make demo` (manual), then `make verify`.

### Verification

- `make verify` asserts SonarQube `UP`; MCP version; `initialize` →
  `tools/list`; write tools absent (or present when write mode was opted in,
  read from effective compose config); an authenticated `tools/call` as
  `mcp-agent`; CE `SUCCESS`; issues > 0; and **hotspots/security issues > 0**.
  Only counts/statuses are printed.
- Rotation test: old token invalid, new valid, an admin control token and a
  non-prefixed `mcp-agent` token survive, plus a stale `SONARQUBE_TOKEN`
  exported in the shell does not affect the recreated container.
- Data survival: `make down && make up` keeps project, token and issue count.
- Config patch: twice on a commented fixture; one entry, comments intact;
  missing `mcp.servers` fails without writing.

## Risks

- Docker Desktop VM `vm.max_map_count` starts at 262144; the fix does not
  survive a Docker Desktop restart (`make up` re-prompts).
- The restricted `mcp-agent` token may be insufficient for HTTP-mode analyzer
  initialization (`analyze_code_snippet`); Task 6 probes it. If it fails, the
  minimum extra permission (or dropping the `analysis` toolset) is surfaced
  for a decision rather than silently granting admin.
- Community Build ignores `branch`/`pullRequest` and lacks paid taint
  analysis; the demo relies only on hotspot/deterministic rules.
- A running OpenCode process keeps the old token until restarted; extra
  `SONARQUBE_TOKEN` exports can shadow `.env` — handled explicitly for
  compose, documented for clients.
- `.env` holds admin + agent passwords and the token, 0600 only. No LAN or
  cloud exposure.

## Open for the builder

Exact permission keys and API parameter names on 26.12 (verify against the
live `/web_api` and the endpoints themselves), the sample's final content,
and the MCP handshake curl details.
