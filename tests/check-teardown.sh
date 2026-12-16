#!/usr/bin/env bash
# Stops and restarts the stack to prove that `make stop` keeps the data and a declined
# `make reset` changes nothing. Not part of `make test`: it takes a few minutes.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $1"; exit 1; }
val() { sed -n "s/^$1=//p" .env | head -n1; }
env_sum() { sort .env | shasum -a 256 | cut -d' ' -f1; }
volumes() { docker volume ls --format '{{.Name}}' | grep -c '^sonarqube-mcp_' || true; }
issues() {
  printf 'user = "%s:"\n' "$(val SONARQUBE_TOKEN)" \
    | curl -sS --config - "http://127.0.0.1:2500/api/issues/search?components=$(val SONAR_PROJECT_KEY)&ps=1" \
    | python3 -c 'import json,sys;print(json.load(sys.stdin).get("total", -1))'
}

before_issues=$(issues)
[[ "$before_issues" -gt 0 ]] || fail "no issues to compare; run: make demo"
before_env=$(env_sum)

echo "1/3 a declined reset changes nothing"
if out=$(printf 'n\n' | make reset 2>&1); then fail "a declined reset exited 0"; fi
grep -q "Aborted" <<<"$out" || fail "reset did not ask for confirmation"
if make reset </dev/null >/dev/null 2>&1; then fail "a reset without an answer exited 0"; fi
[[ "$(volumes)" == "5" ]] || fail "volumes removed by a declined reset"
[[ "$before_env" == "$(env_sum)" ]] || fail ".env changed by a declined reset"
[[ -n "$(docker compose ps -q sonarqube)" ]] || fail "a declined reset stopped the stack"

echo "2/3 make stop keeps the data"
make stop >/dev/null 2>&1 || fail "make stop failed"
[[ -z "$(docker compose ps -q)" ]] || fail "containers still running after make stop"
[[ "$(volumes)" == "5" ]] || fail "make stop removed volumes"
[[ -f .env ]] || fail "make stop removed .env"

echo "3/3 make start brings the same data back"
make start >/dev/null 2>&1 || fail "make start failed"
[[ "$before_env" == "$(env_sum)" ]] || fail ".env changed across down/up (credentials were regenerated)"
make verify >/dev/null 2>&1 || fail "make verify failed after down/up"
after_issues=-1
for _ in $(seq 1 30); do # the search index may still be loading right after a restart
  after_issues=$(issues)
  [[ "$after_issues" == "$before_issues" ]] && break
  sleep 2
done
[[ "$after_issues" == "$before_issues" ]] || fail "issue count changed across down/up ($before_issues -> $after_issues)"
echo "teardown checks: OK (issues: $before_issues)"
