# Local SonarQube + MCP Server Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A reproducible Docker Compose stack with Postgres, SonarQube Community Build 26.12 and the official SonarQube MCP server (HTTP, read-only default, non-admin token), wired into OpenCode's global config, with a demo scan that proves the MCP tools return real issues and security findings.

**Architecture:** `db` (Postgres 17, volume at `/var/lib/postgresql/data`, unpublished), `sonarqube` (`127.0.0.1:2500`), `mcp` (`127.0.0.1:2501`, Streamable HTTP, read-only). Bootstrap creates `admin` (strong password, provisioning only) and `mcp-agent` (Browse + Execute Analysis only), provisions the demo project and an agent USER token into a 0600 `.env`. The scanner runs from the host with `SONAR_TOKEN` in its environment.

**Tech Stack:** Docker 29 / Compose v5, Bash, curl (config-on-stdin), Python 3 stdlib, SonarQube Community Build, `sonarsource/sonarqube-mcp`, `sonarsource/sonar-scanner-cli`, OpenCode remote MCP config.

**Spec:** `docs/superpowers/specs/2026-12-10-sonarqube-mcp-local-design.md`

## Global Constraints

- Pinned images: `sonarqube:26.12.0.136340-community`, `sonarsource/sonarqube-mcp:1.34.0.5518`, `sonarsource/sonar-scanner-cli:12.5`, `postgres:17`, `alpine:3`. All tags verified on Docker Hub with arm64 manifests (scanner: `12.5`, 200 OK).
- Postgres data volume mounts at `/var/lib/postgresql/data`.
- Ports (user decision, 2500-2600 range, same on host and container): SonarQube `127.0.0.1:2500:2500` (`SONAR_WEB_PORT=2500`), MCP `127.0.0.1:2501:2501` (`SONARQUBE_HTTP_PORT=2501`), Postgres `PGPORT=2502` inside the compose network only. `db` has no `ports`.
- MCP defaults: `SONARQUBE_TRANSPORT=http`, `SONARQUBE_HTTP_HOST=0.0.0.0`, `SONARQUBE_HTTP_PORT=2501`, `SONARQUBE_READ_ONLY=true`, `TELEMETRY_DISABLED=true`, `SONARQUBE_TOOLSETS=projects,issues,security-hotspots,quality-gates,measures,analysis,rules`.
- Passwords: at least 12 chars with upper, lower, digit and special. Generator: `printf 'Aa1!%s' "$(openssl rand -hex 12)"` (28 chars, deterministic classes).
- `.env` is gitignored, `.env.bak` is gitignored, both `chmod 600`. No script, Make recipe, log or verification line may print a token or password. `make token-env` is the only target allowed to print a token *command* (not the value).
- No secret in process arguments: forbid `curl -u/--user`, `-Dsonar.token`, and `password=`/`token=` in argv. API auth/password fields go through a curl config on stdin (`curl --config -`); the scanner receives `SONAR_TOKEN` through its environment.
- Compose precedence: shell `SONARQUBE_TOKEN` overrides `.env`, so every compose call that starts `mcp` must pass the `.env` value explicitly: `SONARQUBE_TOKEN="$(scripts/sonar.sh get SONARQUBE_TOKEN)" docker compose …`.
- `SONARQUBE_READ_ONLY` may be overridden by the shell (opt-in writes); do not unset it.
- Token names start with `opencode-mcp-`; only names with that prefix are ever revoked.
- `mcp-agent` gets only global Execute Analysis and project Browse. It must never receive `admin`, `provisioning`, `gateadmin`, `profileadmin`, or `issueadmin`.
- Demo must yield both quality issues and security findings: weak hashing (`python:S4790`) and disabled TLS verification (`python:S4830`), plus deterministic rules. No taint-dependent expectations.
- `make verify` fails if issues = 0 **or** security findings (hotspots or SECURITY issues) = 0, and waits for the latest CE activity to reach `SUCCESS` (≤120 s). It respects the effective write mode.
- `make down` keeps data; `make reset` deletes data only after an explicit `y`.

## Review Focus

1. **Second `make up`** must reuse password/token/project unchanged and never rotate anything. Tested in Task 3 Step 8 and Task 9 Step 5.
2. **`make down && make up`** must preserve data (volume at `/var/lib/postgresql/data`): project, token and issue count identical. Tested in Task 9 Step 5.
3. **`make opencode` on the real commented JSONC, twice** must add exactly one live entry, preserve comments/entries, and fail loudly (no write) when `mcp.servers` is absent or the block is inline. Tested in Task 8 Steps 1–5.
4. **A stale `SONARQUBE_TOKEN` exported in the shell** must not leak into the recreated `mcp` service or rotation. Tested in Task 4 Step 3 and Task 7 Step 5.
5. **A restricted `mcp-agent` token** must be enough for verification and, if possible, snippet analysis; write tools must follow the opt-in mode. Tested in Task 6.

---

## File Structure

```
.gitignore              .env, .env.bak, .scannerwork
.env.example            documented keys
docker-compose.yml      db, sonarqube, mcp
Makefile                up/down/reset/test/logs/status/open/demo/scan/opencode/generate-token/token-env/verify
scripts/sysctl.sh       skip-if-sufficient, consent, raise-only, persistence note
scripts/sonar.sh        get|bootstrap|rotate; stdin-config API helper; ensure-project/user
scripts/scan.sh         provision via admin, scan with agent token
scripts/verify.sh       handshake, write-mode-aware tools, tool call, CE wait, issues+security
scripts/opencode.sh     fail-loud, comment-preserving, idempotent patch
sample/app.py           deterministic issues + md5 + unverified TLS
tests/check-compose.sh  compose assertions (incl. volume target)
tests/check-hygiene.sh  gitignore + 0600, no `|| true`
tests/check-sysctl.sh   docker-stub paths, never applies for real
tests/check-secrets.sh  no secrets in argv patterns
tests/check-opencode.sh fixture, comments, idempotency, fail-loud
tests/check-env.sh      .env keys, permissions, token identity, password policy
tests/fixtures/opencode.jsonc  commented config with a commented sonarqube entry
README.md               runbook
```

---

### Task 1: Repo skeleton, compose definition, hygiene, static checks

**Files:**
- Create: `docker-compose.yml`, `.env.example`, `.gitignore`
- Create: `tests/check-compose.sh`, `tests/check-hygiene.sh`
- Create: `Makefile` (`test` target)

**Interfaces:**
- Consumes: nothing.
- Produces: services `db`, `sonarqube`, `mcp`; project name `sonarqube-mcp`; volumes `postgresql`, `sonarqube_data`, `sonarqube_extensions`, `sonarqube_logs`, `sonarqube_temp`; `make test`.

- [ ] **Step 1: `git init` and write the failing static checks**

`tests/check-compose.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cfg=$(docker compose config --format json)
py() { python3 -c "$1" <<<"$cfg"; }
assert() { [[ "$2" == "$3" ]] || { echo "FAIL $1: '$2' != '$3'"; exit 1; }; }

assert 'services' "$(py 'import json,sys;print(",".join(sorted(json.load(sys.stdin)["services"])))')" 'db,mcp,sonarqube'
assert 'sonarqube image' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["image"])')" 'sonarqube:26.12.0.136340-community'
assert 'mcp image' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["image"])')" 'sonarsource/sonarqube-mcp:1.34.0.5518'
assert 'postgres image' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["db"]["image"])')" 'postgres:17'
assert 'db unpublished' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["db"].get("ports","<none>"))')" '<none>'
assert 'db volume target' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["db"]["volumes"][0]["target"])')" '/var/lib/postgresql/data'
assert 'sq loopback' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["ports"][0]["host_ip"])')" '127.0.0.1'
assert 'mcp loopback' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["ports"][0]["host_ip"])')" '127.0.0.1'
assert 'mcp read-only' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["SONARQUBE_READ_ONLY"])')" 'true'
assert 'mcp telemetry' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["TELEMETRY_DISABLED"])')" 'true'
assert 'mcp transport' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["SONARQUBE_TRANSPORT"])')" 'http'
echo "compose checks: OK"
```

`tests/check-hygiene.sh` (explicit `if`s, no `|| true`; mode is checked only when the file exists, and `check-env.sh` later requires it):

```bash
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! git check-ignore -q .env; then echo "FAIL: .env not ignored"; exit 1; fi
if git check-ignore -q .env.example; then echo "FAIL: .env.example ignored"; exit 1; fi
if ! git check-ignore -q .env.bak; then echo "FAIL: .env.bak not ignored"; exit 1; fi
if [[ -f .env ]]; then
  mode=$(stat -f %Lp .env)
  if [[ "$mode" != "600" ]]; then echo "FAIL: .env mode $mode != 600"; exit 1; fi
fi
echo "hygiene checks: OK"
```

`Makefile` (partial):

```make
SHELL := /bin/bash
.DEFAULT_GOAL := up
.PHONY: test
test:
	@bash tests/check-compose.sh
	@bash tests/check-hygiene.sh
```

- [ ] **Step 2: Run to verify it fails**

Run: `make test`
Expected: FAIL — no `docker-compose.yml` / `.env.example`.

- [ ] **Step 3: Write the three files**

`docker-compose.yml`:

```yaml
name: sonarqube-mcp

services:
  db:
    image: postgres:17
    environment:
      POSTGRES_USER: sonar
      POSTGRES_PASSWORD: sonar
      POSTGRES_DB: sonar
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -d $${POSTGRES_DB} -U $${POSTGRES_USER}"]
      interval: 10s
      timeout: 5s
      retries: 10
    volumes:
      - postgresql:/var/lib/postgresql/data

  sonarqube:
    image: sonarqube:26.12.0.136340-community
    depends_on:
      db:
        condition: service_healthy
    environment:
      SONAR_JDBC_URL: jdbc:postgresql://db:2502/sonar
      SONAR_JDBC_USERNAME: sonar
      SONAR_JDBC_PASSWORD: sonar
    volumes:
      - sonarqube_data:/opt/sonarqube/data
      - sonarqube_extensions:/opt/sonarqube/extensions
      - sonarqube_logs:/opt/sonarqube/logs
      - sonarqube_temp:/opt/sonarqube/temp
    ports:
      - "127.0.0.1:2500:2500"
    ulimits:
      nofile:
        soft: 131072
        hard: 131072
      nproc: 8192

  mcp:
    image: sonarsource/sonarqube-mcp:1.34.0.5518
    depends_on:
      sonarqube:
        condition: service_started
    restart: unless-stopped
    environment:
      SONARQUBE_URL: http://sonarqube:2500
      SONARQUBE_TOKEN: ${SONARQUBE_TOKEN:-}
      SONARQUBE_TRANSPORT: http
      SONARQUBE_HTTP_HOST: 0.0.0.0
      SONARQUBE_HTTP_PORT: 2501
      SONARQUBE_READ_ONLY: ${SONARQUBE_READ_ONLY:-true}
      SONARQUBE_TOOLSETS: projects,issues,security-hotspots,quality-gates,measures,analysis,rules
      TELEMETRY_DISABLED: "true"
    ports:
      - "127.0.0.1:2501:2501"

volumes:
  postgresql:
  sonarqube_data:
  sonarqube_extensions:
  sonarqube_logs:
  sonarqube_temp:
```

`.env.example`:

```bash
# Generated by `make up`; do not commit the real .env (mode 600).
SONAR_ADMIN_PASSWORD=
SONAR_MCP_USER=mcp-agent
SONAR_MCP_PASSWORD=
SONARQUBE_TOKEN=
SONAR_PROJECT_KEY=vulnerability-scanner-demo
```

`.gitignore`:

```gitignore
.env
.env.bak
.scannerwork/
.scratch/
```

- [ ] **Step 4: Run to verify it passes**

Run: `make test`
Expected: `compose checks: OK`, `hygiene checks: OK`.

- [ ] **Step 5: Commit**

```bash
git add .gitignore .env.example docker-compose.yml Makefile tests/
git commit -m "chore: compose stack and static checks"
```

---

### Task 2: Sysctl guard (consent, raise-only, testable via docker stub)

**Files:**
- Create: `scripts/sysctl.sh`, `tests/check-sysctl.sh`
- Modify: `Makefile` (`test`)

**Interfaces:**
- Consumes: nothing.
- Produces: `scripts/sysctl.sh [current-value]`. Exit 0 when value ≥ 524288 or after a consented fix; exit 1 when declined. `ASSUME_YES=1` skips the prompt (never used by `make test`). Only raises, never lowers.

- [ ] **Step 1: Write the failing test**

`tests/check-sysctl.sh` (a fake `docker` on PATH; the real VM is never touched by the test):

```bash
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
stub=$(mktemp -d)
cat >"$stub/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${STUB_LOG:?}"
case "$*" in
  *"sysctl -n vm.max_map_count"*) echo "${STUB_VALUE:-100}" ;;
  *nsenter*) : ;;
  *) : ;;
esac
EOF
chmod +x "$stub/docker"
real_before=$(docker run --rm alpine:3 sysctl -n vm.max_map_count)

# sufficient: no prompt, no privileged container, no docker calls needed
log1=$(mktemp)
out=$(STUB_LOG="$log1" PATH="$stub:$PATH" scripts/sysctl.sh 524288)
if ! grep -q "ok" <<<"$out"; then echo "FAIL: expected ok"; exit 1; fi
if [[ -s "$log1" ]]; then echo "FAIL: sufficient value called docker"; exit 1; fi

# declined / non-interactive: non-zero, no apply
log2=$(mktemp)
if STUB_LOG="$log2" PATH="$stub:$PATH" scripts/sysctl.sh 100 </dev/null >/dev/null 2>&1; then
  echo "FAIL: low value accepted without consent"; exit 1
fi
if [[ -s "$log2" ]]; then echo "FAIL: declined path called docker"; exit 1; fi

# apply with consent: stub records nsenter, real VM untouched
log3=$(mktemp)
ASSUME_YES=1 STUB_LOG="$log3" PATH="$stub:$PATH" scripts/sysctl.sh 100 >/dev/null
if ! grep -q "nsenter" "$log3"; then echo "FAIL: no apply recorded"; exit 1; fi

# never lowers an already higher value
log4=$(mktemp)
ASSUME_YES=1 STUB_LOG="$log4" PATH="$stub:$PATH" scripts/sysctl.sh 1048576 >/dev/null
if grep -q "nsenter" "$log4"; then echo "FAIL: lowered/attempted a higher value"; exit 1; fi

real_after=$(docker run --rm alpine:3 sysctl -n vm.max_map_count)
[[ "$real_before" == "$real_after" ]] || { echo "FAIL: test changed the real VM"; exit 1; }
echo "sysctl checks: OK"
```

Add `@bash tests/check-sysctl.sh` to `make test`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/check-sysctl.sh`
Expected: FAIL — `scripts/sysctl.sh: No such file`.

- [ ] **Step 3: Write `scripts/sysctl.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail
MIN=524288
IMAGE=alpine:3

current=${1:-$(docker run --rm "$IMAGE" sysctl -n vm.max_map_count)}

if (( current >= MIN )); then
  echo "vm.max_map_count=$current (ok, >= $MIN)"
  exit 0
fi

echo "vm.max_map_count=$current, SonarQube 26.x needs >= $MIN."
echo "The fix runs a privileged helper container (--privileged --pid=host)."
echo "It changes the Docker Desktop Linux VM and is lost when Docker Desktop restarts;"
echo "the next 'make up' re-applies it. It only raises the value, never lowers it."

if [[ "${ASSUME_YES:-}" != "1" ]]; then
  read -r -p "Apply now? [y/N] " answer || answer=n
  if [[ "$answer" != [yY] ]]; then
    echo "Skipped. Set vm.max_map_count=$MIN (or higher) in the Docker VM and rerun." >&2
    exit 1
  fi
fi

docker run --rm --privileged --pid=host "$IMAGE" \
  nsenter -t 1 -m -- sysctl -w "vm.max_map_count=$MIN" >/dev/null
echo "Applied."
```

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/check-sysctl.sh`
Expected: `sysctl checks: OK`; the real VM value is unchanged by the test.

- [ ] **Step 5: Commit**

```bash
git add scripts/sysctl.sh tests/check-sysctl.sh Makefile
git commit -m "feat: consent-gated, raise-only vm.max_map_count guard"
```

---

### Task 3: Bootstrap — strong passwords, non-admin agent, agent token, 0600 env

**Files:**
- Create: `scripts/sonar.sh`, `tests/check-env.sh`
- Modify: `Makefile` (`up`, `status`, `logs`; `test` runs `check-env.sh` only after `.env` exists — see Step 7)

**Interfaces:**
- Consumes: compose `db` + `sonarqube`.
- Produces: `scripts/sonar.sh get KEY` (prints one value from `.env`), `bootstrap`, and helpers reused in Task 7: `api METHOD PATH [config-lines…]`, `gen_password`, `ensure_admin_password`, `ensure_agent_user`, `ensure_project KEY NAME`, `ensure_token`, `new_token_name`.
- `.env` keys: `SONAR_ADMIN_PASSWORD`, `SONAR_MCP_USER=mcp-agent`, `SONAR_MCP_PASSWORD`, `SONARQUBE_TOKEN`, `SONAR_PROJECT_KEY=vulnerability-scanner-demo`.

- [ ] **Step 1: Confirm API names on the running version (before writing code)**

After the first `docker compose up -d db sonarqube` succeeds, open
`http://127.0.0.1:2500/web_api/api/users`,
`…/permissions`, `…/user_tokens`, `…/projects`, `…/components` and call each
endpoint once. Record the parameter names used in the script. Expected, to be
confirmed rather than assumed:

- `POST /api/users/create` — `login`, `name`, `password` (add `local=true` if the version requires it).
- `POST /api/users/change_password` — `login`, `previousPassword`, `password`.
- `POST /api/permissions/add_user` — `login`, `permission`; `projectKey` for project-level.
- Permission keys: global `scan` (Execute Analysis), project `user` (Browse). If 26.12 exposes a global Browse key, use it instead of per-project grants.
- `POST /api/user_tokens/generate` — `login` optional, `name`, `type` default USER_TOKEN. **No `/create` fallback**; if `generate` is absent, stop and report.
- `GET /api/user_tokens/search` — `login`.
- `POST /api/projects/create` — `project`, `name`.
- `GET /api/components/show` — `component`.

If any expected name differs, update this task's commands before continuing.

- [ ] **Step 2: Write the failing checks**

`tests/check-env.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -f .env ]] || { echo "FAIL: .env missing"; exit 1; }
[[ "$(stat -f %Lp .env)" == "600" ]] || { echo "FAIL: .env not 600"; exit 1; }
for key in SONAR_ADMIN_PASSWORD SONAR_MCP_PASSWORD SONARQUBE_TOKEN; do
  grep -q "^${key}=.\\+" .env || { echo "FAIL: $key missing/empty"; exit 1; }
done
grep -q '^SONAR_MCP_USER=mcp-agent$' .env || { echo "FAIL: agent user"; exit 1; }
grep -q '^SONAR_PROJECT_KEY=vulnerability-scanner-demo$' .env || { echo "FAIL: project key"; exit 1; }

# password policy: >=12 chars, all four classes (values are never printed)
check_pw() {
  local pw=$1
  (( ${#pw} >= 12 )) && [[ "$pw" =~ [A-Z] ]] && [[ "$pw" =~ [a-z] ]] \
    && [[ "$pw" =~ [0-9] ]] && [[ "$pw" =~ [^A-Za-z0-9] ]]
}
check_pw "$(sed -n 's/^SONAR_ADMIN_PASSWORD=//p' .env)" || { echo "FAIL: admin password policy"; exit 1; }
check_pw "$(sed -n 's/^SONAR_MCP_PASSWORD=//p' .env)"   || { echo "FAIL: agent password policy"; exit 1; }

token=$(sed -n 's/^SONARQUBE_TOKEN=//p' .env)
current=$(curl -sS --config - http://127.0.0.1:2500/api/users/current <<EOF | python3 -c 'import json,sys;print(json.load(sys.stdin)["login"])'
user = "$token:"
EOF
)
[[ "$current" == "mcp-agent" ]] || { echo "FAIL: token is not the agent user"; exit 1; }
echo "env checks: OK"
```

- [ ] **Step 3: Run to verify it fails**

Run: `bash tests/check-env.sh`
Expected: FAIL — `.env` missing.

- [ ] **Step 4: Write `scripts/sonar.sh`**

Required behavior:

1. `umask 077`; repo root resolution; `SONAR_URL=http://127.0.0.1:2500`.
2. `gen_password` = `printf 'Aa1!%s' "$(openssl rand -hex 12)"`.
3. `api METHOD PATH [config-line…]` sends auth + any `data-urlencode = "…"` lines through a **curl config on stdin** (`curl --config -`); secrets never appear on a command line. It returns the HTTP status and stores the body in a 0600 temp file.
4. `wait_for_up`: poll `/api/system/status` every 5 s, ≤300 s, succeed on `.status == "UP"`.
5. `ensure_admin_password`: read or generate `SONAR_ADMIN_PASSWORD`; validate as `admin`; if invalid and `admin:admin` works, `change_password` (password in the stdin config); else exit 1 with the manual UI steps.
6. `ensure_agent_user`: if `GET /api/users/show?login=mcp-agent` is 404, `api/users/create` with a generated `SONAR_MCP_PASSWORD` (password in the stdin config). Then ensure global `scan` and project `user` (Browse) on the demo project, using the confirmed keys from Step 1. Never grant admin/provisioning/gateadmin/profileadmin.
7. `ensure_project KEY NAME`: create if missing (admin). Then grant Browse to `mcp-agent` (idempotent).
8. `ensure_token`: validate `SONARQUBE_TOKEN`; if valid, verify `/api/users/current` reports `mcp-agent`. Otherwise `POST /api/user_tokens/generate` **as `mcp-agent`** (auth = agent login) with `name=$(new_token_name)`; capture `.token`. No `/create` fallback.
9. Persist all five keys via `env_set` (temp file + `mv`, `chmod 600`), never with `set -x` and never echoed.
10. Print only: `SonarQube UP`, `agent: mcp-agent`, `project: <key>`, `token: provisioned` (never a value).

- [ ] **Step 5: Add `make up` (db + sonarqube + bootstrap), `status`, `logs`**

```make
up:
	@bash scripts/sysctl.sh
	@docker compose up -d db sonarqube
	@bash scripts/sonar.sh bootstrap
	@echo "SonarQube: http://127.0.0.1:2500 (admin password in .env; MCP user: mcp-agent)"

status:
	@docker compose ps
	@curl -s http://127.0.0.1:2500/api/system/status | python3 -c 'import json,sys;print("SonarQube:",json.load(sys.stdin)["status"])'

logs:
	@docker compose logs -f --tail=100 $(SERVICE)
```

- [ ] **Step 6: Run to verify it passes**

Run: `make up` then `bash tests/check-env.sh`
Expected: `SonarQube UP`, `agent: mcp-agent`, `token: provisioned`; `env checks: OK`.
Also: `make up | grep -c squ_` → `0`; effective agent permissions contain `scan` and exclude `admin`/`provisioning` (check via `api/permissions/users`, print names only).

- [ ] **Step 7: Never leak the token through Make or shell traces**

Run: `make up 2>&1 | grep -c 'squ_'` → `0`. `grep -c '^SONARQUBE_TOKEN=squ_' .env` → `1`.

Wire `check-env.sh` into `make test` **conditionally** so a fresh clone's `make test` still works:

```make
test:
	@bash tests/check-compose.sh
	@bash tests/check-hygiene.sh
	@if [[ -f .env ]]; then bash tests/check-env.sh; fi
```

- [ ] **Step 8: Idempotency (Review Focus 1)**

Store token/password in shell variables, run `make up` again, compare with `cmp` on temp copies (no values printed). Expected: unchanged; no new token in `api/user_tokens/search?login=mcp-agent` (count stays 1).

- [ ] **Step 9: Declined sysctl blocks startup (Review Focus 4)**

Run: `docker compose down; printf 'n\n' | make up`
Expected: non-zero, `Skipped.`, `docker compose ps -q sonarqube` empty.

- [ ] **Step 10: Commit**

```bash
git add Makefile scripts/sonar.sh tests/
git commit -m "feat: bootstrap admin, restricted agent user and agent token"
```

---

### Task 4: MCP service with explicit `.env` token, health, stale-env test

**Files:**
- Modify: `Makefile` (`up`, `status`)

**Interfaces:**
- Consumes: `.env` agent token, compose `mcp`.
- Produces: `/health` and `/info`; `make up` starts `mcp` with the `.env` token even when a stale `SONARQUBE_TOKEN` is exported.

- [ ] **Step 1: Write the failing check**

```bash
[[ "$(docker compose ps -q mcp)" != "" ]] && curl -sf http://127.0.0.1:2501/health
```

Expected: not running / connection refused.

- [ ] **Step 2: Extend `up` with the explicit token**

```make
	@SONARQUBE_TOKEN="$$(bash scripts/sonar.sh get SONARQUBE_TOKEN)" docker compose up -d mcp
	@for i in $$(seq 1 60); do curl -sf http://127.0.0.1:2501/health >/dev/null && break; sleep 2; done
	@curl -sf http://127.0.0.1:2501/health >/dev/null || { echo "MCP unhealthy; run: make logs SERVICE=mcp"; exit 1; }
```

Do not unset `SONARQUBE_READ_ONLY` (write opt-in must survive). Add `MCP: http://127.0.0.1:2501/mcp` to the final echo and `/info` to `status`.

- [ ] **Step 3: Verify it passes, including a stale exported token (Review Focus 4)**

```bash
make up
SONARQUBE_TOKEN=stale-bogus-value make up
curl -sf http://127.0.0.1:2501/health && echo "healthy with stale shell token"
```

Expected: healthy both times; effective mcp token equals `.env` (compare SHA-256 of the two values inside one command, print only `token-match: yes`):

```bash
a=$(bash scripts/sonar.sh get SONARQUBE_TOKEN | shasum -a 256)
b=$(SONARQUBE_TOKEN="$(bash scripts/sonar.sh get SONARQUBE_TOKEN)" docker compose config --format json \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["SONARQUBE_TOKEN"])' | shasum -a 256)
[[ "$a" == "$b" ]] && echo "token-match: yes"
```

Note: the `mcp` service does not have a healthcheck; the wait above is the gate.

- [ ] **Step 4: Commit**

```bash
git add Makefile
git commit -m "feat: start MCP with explicit agent token and health gate"
```

---

### Task 5: Demo security findings, provisioning-aware scanner

**Files:**
- Create: `sample/app.py`, `scripts/scan.sh`
- Modify: `Makefile` (`demo`, `scan`)

**Interfaces:**
- Consumes: `scripts/sonar.sh ensure-project` (admin provisioning), agent token.
- Produces: `scripts/scan.sh DIR [KEY] [NAME]`; `make demo`; `make scan DIR=… [KEY=…] [NAME=…]`. Scanner gets `SONAR_TOKEN` via `docker run -e SONAR_TOKEN`, never `-Dsonar.token`.

- [ ] **Step 1: Write the failing checks**

```bash
curl -s http://127.0.0.1:2500/api/components/show?component=vulnerability-scanner-demo | grep -q '"key"' && echo exists || echo missing
docker manifest inspect sonarsource/sonar-scanner-cli:12.5 >/dev/null && echo scanner-tag-ok
```

Expected: project missing (or 0 issues) and `scanner-tag-ok`.

- [ ] **Step 2: Write `sample/app.py`**

Must include, under 40 lines:

- `hashlib.md5(...)` → `python:S4790` (security hotspot, weak hashing).
- `ssl._create_unverified_context()` → `python:S4830` (security hotspot, disabled TLS verification).
- One unused local variable, one unused function parameter, one empty `if` block, one string literal repeated ≥3 times, one function with >7 parameters, unreachable code after `return`.
- No SQL/XSS examples (taint analysis is paid); no network calls at import time.

- [ ] **Step 3: Confirm issue/hotspot API params on the running version**

Before writing Step 4, call (with the agent token) and confirm 200s:

```bash
curl -s "…/api/hotspots/search?projectKey=vulnerability-scanner-demo&ps=1"
curl -s "…/api/issues/search?componentKeys=vulnerability-scanner-demo&ps=1"
```

Use the names the version accepts (`componentKeys` for project scope on issues; `projectKey` for hotspots). If either differs, update the scripts in this task and Task 6 accordingly.

- [ ] **Step 4: Write `scripts/scan.sh`**

Behavior:

1. Resolve `DIR` absolute. Derive `KEY`: if `${DIR}/sonar-project.properties` exists, read `sonar.projectKey=` from it and pass **no** project/name/sources args; otherwise `KEY=${2:-sanitized basename}`, `NAME=${3:-basename}`.
2. `bash scripts/sonar.sh ensure-project "$KEY" "$NAME"` (admin creates + grants Browse to `mcp-agent`). Idempotent.
3. Run with the agent token in the environment, not in argv:

```bash
SONAR_TOKEN="$(bash scripts/sonar.sh get SONARQUBE_TOKEN)" \
docker run --rm -v "$DIR:/usr/src:ro" -w /usr/src \
  --add-host=host.docker.internal:host-gateway \
  -e SONAR_TOKEN \
  sonarsource/sonar-scanner-cli:12.5 \
  -Dsonar.host.url=http://host.docker.internal:2500 \
  -Dsonar.working.directory=/tmp/sonar-work \
  "${PROJECT_ARGS[@]}"
```

4. Never echo the command; exit with the scanner's status.

- [ ] **Step 5: Add targets**

```make
demo:
	@bash scripts/scan.sh sample

scan:
	@test -n "$(DIR)" || { echo "usage: make scan DIR=/path [KEY=...] [NAME=...]"; exit 1; }
	@bash scripts/scan.sh "$(DIR)" "$(KEY)" "$(NAME)"
```

- [ ] **Step 6: Run to verify demo findings (Review Focus for security)**

Run: `make demo`.

Poll CE and count (statuses/counts only):

```bash
# CE wait (agent token)
until curl -sS --config - "…/api/ce/activity?component=$KEY&ps=1&onlyCurrents=true" <<EOF | grep -q '"status":"SUCCESS"'
user = "$(bash scripts/sonar.sh get SONARQUBE_TOKEN):"
EOF
do sleep 2; done

# issues
curl -sS --config - "…/api/issues/search?componentKeys=$KEY&ps=1" <<EOF | python3 -c 'import json,sys;print("issues:",json.load(sys.stdin)["total"])'
user = "$(bash scripts/sonar.sh get SONARQUBE_TOKEN):"
EOF

# hotspots
curl -sS --config - "…/api/hotspots/search?projectKey=$KEY&ps=1" <<EOF | python3 -c 'import json,sys;d=json.load(sys.stdin);print("hotspots:",d["paging"]["total"]);print(sorted({h["ruleKey"] for h in d["hotspots"]}))'
user = "$(bash scripts/sonar.sh get SONARQUBE_TOKEN):"
EOF
```

Expected: `issues ≥ 1`, `hotspots ≥ 1`, and the rule set contains `python:S4790` and/or `python:S4830`. If hotspots = 0, adjust the sample (add the missing construct) and rerun until both classes fire; do not proceed otherwise.

- [ ] **Step 7: Verify properties respect (Review Focus 5)**

Create a temp dir with a copy of the sample and `sonar.projectKey=props-demo-<ts>`, run `bash scripts/scan.sh "$tmp"`, then assert `/api/components/show?component=props-demo-…` exists and no `"$tmp"`-named project was created. Remove the temp dir.

- [ ] **Step 8: Commit**

```bash
git add sample scripts/scan.sh Makefile
git commit -m "feat: demo security findings and provisioning-aware scanner"
```

---

### Task 6: `make verify` — write-mode aware, security required

**Files:**
- Create: `scripts/verify.sh`, `tests/check-secrets.sh`
- Modify: `Makefile` (`verify`, `test`)

**Interfaces:**
- Consumes: agent token, demo project, MCP.
- Produces: `make verify`; `tests/check-secrets.sh`.

- [ ] **Step 1: Write the failing checks**

```bash
make verify; echo "exit=$?"
```

Expected: no rule for `verify`.

`tests/check-secrets.sh` must fail on forbidden argv patterns (explicit `if`, no `!`):

```bash
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if grep -rnE 'curl[^#]*(-u|--user)[[:space:]]' scripts/ Makefile; then echo "FAIL: curl credentials in argv"; exit 1; fi
if grep -rn 'sonar\.token' scripts/ Makefile; then echo "FAIL: -Dsonar.token"; exit 1; fi
if grep -rnE '(password|token)=' scripts/ Makefile | grep -vE 'SONAR_TOKEN|env_get|data-urlencode|^[^:]*:[0-9]+:[[:space:]]*#'; then
  echo "FAIL: possible secret in argv"; exit 1
fi
echo "secret checks: OK"
```

- [ ] **Step 2: Write `scripts/verify.sh`**

Order (parse JSON/SSE with `python3`; print only statuses/counts):

1. `/api/system/status` → `UP`.
2. MCP `/info` → version.
3. Effective mode: `SONARQUBE_TOKEN="$(sonar.sh get SONARQUBE_TOKEN)" docker compose config --format json` → `services.mcp.environment.SONARQUBE_READ_ONLY` (`true`/`false`).
4. MCP handshake: POST `/mcp` with `Content-Type`, `Accept: application/json, text/event-stream`, `Authorization: Bearer <agent token>`; `initialize`, then `notifications/initialized`, then `tools/list`; reuse `mcp-session-id` if returned; accept JSON or the last SSE `data:` line.
5. Assert `search_sonar_issues_in_projects` present. If read-only: assert `change_sonar_issue_status` and `change_security_hotspot_status` **absent**. If writes opted in: assert they are **present**; failure either way.
6. `tools/call` `search_my_sonarqube_projects` and assert the demo key appears (proves agent-token auth through MCP).
7. Probe `analysis`: `tools/call` `analyze_code_snippet` with `projectKey`, `fileContent` (8 lines of Python), `language: "python"`. Record success/failure. If it fails with a permission error, stop and print: `mcp-agent lacks analyzer-init permission; decide: minimal extra permission or drop the analysis toolset`. Do not auto-grant.
8. CE wait on `/api/ce/activity?component=$KEY&ps=1&onlyCurrents=true` → `SUCCESS` (≤120 s).
9. `/api/issues/search?componentKeys=$KEY&resolved=false&ps=1` → `total > 0`.
10. Security: `/api/hotspots/search?projectKey=$KEY&ps=1` → `paging.total`; `/api/issues/search?componentKeys=$KEY&impactSoftwareQualities=SECURITY&resolved=false&ps=1` → `total`. Assert `hotspots + security issues > 0`.
11. Print: `SonarQube: UP`, `MCP: <version>`, `tools: N (read-only|writes enabled)`, `issues: N`, `hotspots: N`, `security issues: N`.

- [ ] **Step 3: Add `make verify` and wire `check-secrets.sh`**

```make
verify:
	@bash scripts/verify.sh
```

Add `@bash tests/check-secrets.sh` to `test`.

- [ ] **Step 4: Run to verify it passes**

Run: `make verify`
Expected: exit 0, six status lines, `issues ≥ 1`, `hotspots ≥ 1`; `make verify | grep -c squ_` → `0`; `bash tests/check-secrets.sh` → OK.

- [ ] **Step 5: Negative check**

Run: `SONAR_PROJECT_KEY=no-such-project make verify`
Expected: non-zero at the project/CE step, handshake still passes.

- [ ] **Step 6: Write-mode opt-in check (Review Focus 5)**

Run: `SONARQUBE_READ_ONLY=false make up && make verify`
Expected: `writes enabled`; write tools present; security assertions still pass. Then `make up && make verify` (no exported var) → `read-only`.

- [ ] **Step 7: Commit**

```bash
git add scripts/verify.sh tests/ Makefile
git commit -m "feat: write-mode-aware end-to-end verification with security gate"
```

---

### Task 7: `make generate-token` safe rotation (agent-scoped, stale-env proof)

**Files:**
- Modify: `scripts/sonar.sh` (`rotate`), `Makefile` (`generate-token`, `token-env`)

**Interfaces:**
- Consumes: helpers from Task 3, `verify.sh`.
- Produces: `sonar.sh rotate`, `make generate-token`, `make token-env` (prints the export command, never the token value).

- [ ] **Step 1: Write the failing test**

```bash
agent_old=$(bash scripts/sonar.sh get SONARQUBE_TOKEN)
admin_pw=$(bash scripts/sonar.sh get SONAR_ADMIN_PASSWORD)
admin_tok=$(curl -sS --config - -X POST http://127.0.0.1:2500/api/user_tokens/generate <<EOF | python3 -c 'import json,sys;print(json.load(sys.stdin)["token"])'
user = "admin:$admin_pw"
data-urlencode = "name=keep-me-admin-$(date +%s)"
EOF
)
agent_keep=$(curl -sS --config - -X POST http://127.0.0.1:2500/api/user_tokens/generate <<EOF | python3 -c 'import json,sys;print(json.load(sys.stdin)["token"])'
user = "mcp-agent:$(bash scripts/sonar.sh get SONAR_MCP_PASSWORD)"
data-urlencode = "name=keep-me-agent-$(date +%s)"
EOF
)
make generate-token
```

Expected now: no `generate-token` target.

- [ ] **Step 2: Implement `rotate`**

Order:

1. Generate `name=$(new_token_name)` **as `mcp-agent`**; validate the new token and that `/api/users/current` is `mcp-agent`.
2. Backup `.env` to `.env.bak` (0600, gitignored); `env_set SONARQUBE_TOKEN <new>`.
3. `SONARQUBE_TOKEN="$(env_get SONARQUBE_TOKEN)" docker compose up -d --force-recreate mcp`; wait `/health` ≤120 s.
4. `bash scripts/verify.sh`; on failure restore `.env` from `.env.bak`, recreate with the old token, exit 1.
5. Success: list `api/user_tokens/search?login=mcp-agent`; revoke every name matching `opencode-mcp-*` **except the new one**. Never touch other names or users.
6. Remove `.env.bak`; print `Token rotated. Run: make token-env, then restart OpenCode.`

`make token-env` (Make must not expand `$(sed …)`; `$$` becomes `$` for the shell, and single quotes make the printed line literal so the **user** runs the substitution):

```make
token-env:
	@echo 'export SONARQUBE_TOKEN=$$(sed -n "s/^SONARQUBE_TOKEN=//p" "$(CURDIR)/.env")'
```

- [ ] **Step 3: Add `make generate-token`**

```make
generate-token:
	@bash scripts/sonar.sh rotate
```

- [ ] **Step 4: Run to verify (Review Focus 4)**

Rerun Step 1 with a **stale exported** token: `SONARQUBE_TOKEN=stale-bogus make generate-token`.

Expected: both control tokens still validate (`/api/users/current` for admin and agent); the old agent token fails validation; the new `.env` token works; `make verify` exits 0; `docker compose` effective token hash equals `.env`; `api/user_tokens/search?login=mcp-agent` contains exactly one `opencode-mcp-*` plus `keep-me-agent-*`. Print names/hashes only.

- [ ] **Step 5: Check `make token-env` output**

Run: `make token-env`
Expected: prints `export SONARQUBE_TOKEN=$(sed -n "s/^SONARQUBE_TOKEN=//p" "/abs/path/.env")` and **no** `squ_` value (`make token-env | grep -c squ_` → `0`). Running that printed line exports the token.

- [ ] **Step 6: Commit**

```bash
git add scripts/sonar.sh Makefile
git commit -m "feat: agent-scoped safe token rotation and non-leaking token-env"
```

---

### Task 8: OpenCode global config patch (fail-loud, comments preserved)

**Files:**
- Create: `scripts/opencode.sh`, `tests/check-opencode.sh`, `tests/fixtures/opencode.jsonc`
- Modify: `Makefile` (`opencode`, `test`)

**Interfaces:**
- Consumes: nothing secret.
- Produces: `scripts/opencode.sh` (honors `OPENCODE_CONFIG`, defaults to `$HOME/.config/opencode/opencode.json`); `make opencode`.

- [ ] **Step 1: Write the failing test**

`tests/fixtures/opencode.jsonc` must mirror the real file's shape: `"mcp": {` then `"servers": {` on its own line, a commented entry `// "sonarqube": { … },`, a live entry with a trailing comma, and a final live entry without one.

`tests/check-opencode.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp); cp tests/fixtures/opencode.jsonc "$tmp"
OPENCODE_CONFIG="$tmp" bash scripts/opencode.sh >/dev/null
first=$(shasum -a 256 "$tmp")
OPENCODE_CONFIG="$tmp" bash scripts/opencode.sh >/dev/null
[[ "$first" == "$(shasum -a 256 "$tmp")" ]] || { echo "FAIL: second run changed file"; exit 1; }

# comments and existing entries preserved
if ! grep -q '// "sonarqube":' "$tmp"; then echo "FAIL: comment lost"; exit 1; fi
if ! grep -q '"example-remote"' "$tmp"; then echo "FAIL: existing entry lost"; exit 1; fi
# exactly one live entry (commented one does not count)
if [[ "$(grep -cE '^[[:space:]]*"sonarqube"[[:space:]]*:' "$tmp")" != "1" ]]; then
  echo "FAIL: live sonarqube entry count"; exit 1
fi
grep -q 'Bearer {env:SONARQUBE_TOKEN}' "$tmp" || { echo "FAIL: header"; exit 1; }
# still valid JSON after dropping full-line comments
grep -vE '^[[:space:]]*//' "$tmp" | python3 -c 'import json,sys;json.load(sys.stdin)' \
  || { echo "FAIL: invalid JSON"; exit 1; }

# fail loudly when mcp.servers is absent and do not modify the file
bad=$(mktemp); printf '{\n  "mcp": {}\n}\n' >"$bad"
before=$(shasum -a 256 "$bad")
if OPENCODE_CONFIG="$bad" bash scripts/opencode.sh >/dev/null 2>&1; then
  echo "FAIL: missing servers accepted"; exit 1
fi
[[ "$before" == "$(shasum -a 256 "$bad")" ]] || { echo "FAIL: file modified on failure"; exit 1; }
echo "opencode checks: OK"
```

- [ ] **Step 2: Write `scripts/opencode.sh`**

The entry to insert (full, written out):

```jsonc
"sonarqube": {
  "type": "remote",
  "url": "http://127.0.0.1:2501/mcp",
  "headers": { "Authorization": "Bearer {env:SONARQUBE_TOKEN}" },
  "oauth": false
},
```

Behavior:

1. `CONFIG=${OPENCODE_CONFIG:-$HOME/.config/opencode/opencode.json}`; require the file.
2. Find the first non-commented line matching `^[[:space:]]*"servers"[[:space:]]*:[[:space:]]*\{`; if none, exit 1: `mcp.servers not found; add the entry manually (see README).`
3. Verify the following non-empty line starts with `"` (an entry exists) — otherwise the block is inline/empty and insertion is unsafe → exit 1 without writing.
4. Duplicate check ignores comments: `grep -qE '^[[:space:]]*"sonarqube"[[:space:]]*:'` → print `already configured`, exit 0.
5. Backup to `${CONFIG}.bak_sonarqube_$(date +%Y%m%d%H%M%S)`, keep mode.
6. Insert the entry after the `servers` line using `head`/`printf`/`tail` into a temp file, then `mv`; do not reformat the rest.
7. Print: `Added sonarqube MCP server to <path>.`, `Next: run 'make token-env' and export it, then restart OpenCode.`

- [ ] **Step 3: Add `make opencode` and the test**

```make
opencode:
	@bash scripts/opencode.sh
```

Add `@bash tests/check-opencode.sh` to `test`.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/check-opencode.sh`
Expected: `opencode checks: OK`.

- [ ] **Step 5: Apply to the real config (Review Focus 3)**

Run `make opencode`; expected: `Added …`. Capture counts first, then run `make opencode` again → `already configured`; assert the counts of existing entries and `//` lines are unchanged and exactly one live `"sonarqube"` line exists (`grep -cE`). Do not paste the token into the file.

- [ ] **Step 6: Commit**

```bash
git add scripts/opencode.sh tests/ Makefile
git commit -m "feat: fail-loud, idempotent OpenCode MCP config patch"
```

---

### Task 9: Teardown, data-survival proof, README

**Files:**
- Modify: `Makefile` (`down`, `reset`, `open`), `.gitignore` (verify `.env.bak`)
- Create: `README.md`

**Interfaces:**
- Consumes: everything above.
- Produces: `make down` (keeps volumes), `make reset` (requires `y`, removes volumes + `.env`/`.env.bak`), `make open`, runbook.

- [ ] **Step 1: Write the failing checks**

```bash
make down && docker volume ls --format '{{.Name}}' | grep -q 'sonarqube-mcp_postgresql'
printf 'n\n' | make reset && docker volume ls --format '{{.Name}}' | grep -q 'sonarqube-mcp_postgresql'
```

Expected now: no `down`/`reset` targets.

- [ ] **Step 2: Add targets**

```make
down:
	@docker compose down

reset:
	@read -r -p "Delete ALL SonarQube data and .env? [y/N] " a; [[ "$$a" == "y" ]] || { echo "Aborted."; exit 1; }
	@docker compose down -v
	@rm -f .env .env.bak

open:
	@open http://127.0.0.1:2500
```

- [ ] **Step 3: Run to verify it passes**

Run the two commands from Step 1.
Expected: both exit 0; volumes survive `down` and a declined `reset`.

- [ ] **Step 4: Data survival across down/up (Review Focus 2)**

```bash
before_issues=$(curl -sS --config - "…/api/issues/search?componentKeys=vulnerability-scanner-demo&ps=1" <<EOF | python3 -c 'import json,sys;print(json.load(sys.stdin)["total"])'
user = "$(bash scripts/sonar.sh get SONARQUBE_TOKEN):"
EOF
)
before_token=$(bash scripts/sonar.sh get SONARQUBE_TOKEN | shasum -a 256)
make down && make up && make verify
after_issues=$(…same query…)
after_token=$(bash scripts/sonar.sh get SONARQUBE_TOKEN | shasum -a 256)
[[ "$before_issues" == "$after_issues" ]] && [[ "$before_token" == "$after_token" ]] && echo "data survived: yes"
```

Expected: `data survived: yes`; project still exists; `make verify` passes. This proves the `/var/lib/postgresql/data` mount.

- [ ] **Step 5: Full cycle and idempotency (Review Focus 1)**

Run: `make up` twice (token/password unchanged), then `make verify`, then `printf 'y\n' | make reset` (volumes and `.env` gone), then `make up && make demo && make verify` again. Expected: all pass; second `make up` after reset provisions fresh credentials.

- [ ] **Step 6: Write `README.md`**

Cover: prerequisites (Docker Desktop, ≥8 GB RAM); `make up`; sysctl prompt (why, persistence, raise-only, no automatic test privileged run); users and permissions (`admin` provisioning-only, `mcp-agent` Browse + Execute Analysis); `make opencode` + `make token-env` (run the printed export line; token value is never printed) + restart OpenCode; `make demo`; `make scan DIR=…` (admin provisions, agent scans); read-only default, `SONARQUBE_READ_ONLY=false make up` opt-in; rotation (`make generate-token`, stale shell exports are ignored by design, restart clients); `make down` vs `make reset`; pins/upgrade; Community Build limits (no branch/PR, no paid taint analysis, no dependency risks); secret handling (0600, stdin/env transport, only `make token-env` prints a command); troubleshooting (`make logs SERVICE=mcp`, `/health`, `/api/system/status`, manual admin password steps).

- [ ] **Step 7: Commit**

```bash
git add Makefile README.md .gitignore
git commit -m "docs: runbook, teardown and data-survival proof"
```

---

## Self-Review

- **Spec coverage:** every revision maps to a task — Postgres volume path + survival (Task 1/9), strong passwords (Task 3), security demo + gate (Task 5/6), compose token precedence + stale test (Task 4/7), `token-env` fix (Task 7), sysctl consent/raise-only/stub tests (Task 2), broken test patterns removed (all tests use explicit `if`), non-admin agent (Task 3), no secrets in argv + static check (Task 3/6), config fail-loud/comments/full entry (Task 8), live API parameter verification + no create fallback (Task 3/5/6), scanner tag verified (Global Constraints/Task 5), `.env.bak` ignored + write-mode-aware verify (Task 1/6), real 0600 assertion (Task 1/3).
- **Step scan:** each step is one action with a command and expected result. Script bodies are included only where logic cannot be inferred (sysctl, curl config, scanner args, verify assertions); API parameter names are explicitly marked "confirm on the live version" with the fallback action.
- **Type consistency:** `.env` keys, helper names (`get`, `bootstrap`, `rotate`, `ensure-project`, `ensure_user`), service/volume names, token prefix, target names and error strings are identical across tasks.
- **Review Focus:** all five have an owning task and test steps (Task 3 Step 8/9, Task 9 Step 4, Task 8 Steps 1/4/5, Task 4 Step 3 + Task 7 Step 4, Task 6).
- **Proportion:** longer than the spec because each task carries its verification commands; no full source transcription of the scripts.
