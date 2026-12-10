#!/usr/bin/env bash
# Secrets must never reach a process argument list or the terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $1"; exit 1; }

# static: forbidden ways of handing a secret to a process
if grep -rnE 'curl[^#|]*[[:space:]](-u|--user)[[:space:]]' scripts Makefile; then fail "curl credentials in argv"; fi
if grep -rnE 'curl[^#|]*[[:space:]](-H|--header)[[:space:]]' scripts Makefile; then fail "curl header in argv (use --config -)"; fi
if grep -rn 'sonar\.token' scripts Makefile; then fail "-Dsonar.token"; fi
if grep -rnE '(set|bash|sh) -[a-z]*x' scripts Makefile; then fail "shell tracing enabled"; fi
if grep -nE $'^\t[^@]' Makefile; then fail "Makefile recipe line would be echoed"; fi
if grep -nE '"?\$\{?SONARQUBE_TOKEN\}?"?([[:space:]]|$)' README.md | grep -v 'export SONARQUBE_TOKEN='; then
  fail "README passes the token value as a command argument"
fi

# runtime: sample the process table while the scripts run; no secret may show up in any argv or output
if [[ -f .env ]]; then
  tmp=$(mktemp -d)
  trap 'kill "${sampler:-}" 2>/dev/null || true; rm -rf "$tmp"' EXIT
  canary="argv-canary-$$"
  for k in SONAR_ADMIN_PASSWORD SONAR_MCP_PASSWORD SONARQUBE_TOKEN; do sed -n "s/^$k=//p" .env; done >"$tmp/secrets"
  { cat "$tmp/secrets"; echo "$canary"; } >"$tmp/patterns"
  : >"$tmp/hits"
  ( while :; do ps -axww -o args= | grep -F -f "$tmp/patterns" >>"$tmp/hits" || true; done ) &
  sampler=$!
  # positive control: the sampler must be able to see an argv
  # (the trailing ':' stops bash from exec-ing sleep directly, which would drop the canary argument)
  bash -c 'sleep 1; :' "$canary"
  bash scripts/sonar.sh bootstrap >"$tmp/out" 2>&1 || fail "bootstrap failed while sampling"
  python3 scripts/verify.py >>"$tmp/out" 2>&1 || fail "verify failed while sampling"
  kill "$sampler"; wait "$sampler" 2>/dev/null || true
  grep -q "$canary" "$tmp/hits" || fail "argv sampler is blind"
  if grep -v "$canary" "$tmp/hits" | grep -q .; then fail "a secret appeared in a process argument list"; fi
  if grep -q -F -f "$tmp/secrets" "$tmp/out"; then fail "a secret appeared in script output"; fi
fi
echo "secret checks: OK"
