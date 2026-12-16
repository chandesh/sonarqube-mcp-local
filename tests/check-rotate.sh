#!/usr/bin/env bash
# Token rotation test. Not part of `make test`: it replaces the live token, so re-export it afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
URL=http://127.0.0.1:2500
fail() { echo "FAIL: $1"; exit 1; }
val() { sed -n "s/^$1=//p" .env | head -n1; }
sum() { shasum -a 256 | cut -d' ' -f1; }

# call AUTH METHOD PATH [form k=v ...] -> response body (credentials go through a curl config on stdin)
call() {
  local auth=$1 method=$2 path=$3 kv
  shift 3
  {
    printf 'user = "%s"\n' "$auth"
    for kv in "$@"; do printf 'data-urlencode = "%s"\n' "$kv"; done
  } | curl -sS --config - -X "$method" "$URL$path"
}
login_of() { # TOKEN -> login, or empty when the token is not accepted
  call "$1:" GET /api/users/current | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin).get("login", ""))
except ValueError:
    print("")'
}
new_token() { call "$1" POST /api/user_tokens/generate "name=$2" | python3 -c 'import json,sys;print(json.load(sys.stdin)["token"])'; }
agent_token_names() {
  call "$agent" GET /api/user_tokens/search \
    | python3 -c 'import json,sys;print("\n".join(sorted(t["name"] for t in json.load(sys.stdin)["userTokens"])))'
}
mcp_mode() {
  docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$(docker compose ps -q mcp)" \
    | sed -n 's/^SONARQUBE_READ_ONLY=//p'
}

ts=$(date +%s)
admin="admin:$(val SONAR_ADMIN_PASSWORD)"
agent="mcp-agent:$(val SONAR_MCP_PASSWORD)"
old=$(val SONARQUBE_TOKEN)
keep_admin=$(new_token "$admin" "keep-me-admin-$ts")
keep_agent=$(new_token "$agent" "keep-me-agent-$ts")
new_token "$agent" "opencode-mcp-stale-$ts" >/dev/null # a superseded script token: must be revoked
cleanup() {
  call "$admin" POST /api/user_tokens/revoke "name=keep-me-admin-$ts" >/dev/null || true
  call "$agent" POST /api/user_tokens/revoke "name=keep-me-agent-$ts" >/dev/null || true
}
trap cleanup EXIT

echo "1/4 failed verification rolls back"
before=$(agent_token_names | grep -c '^opencode-mcp-')
if out=$(SONAR_PROJECT_KEY=no-such-project make generate-token 2>&1); then
  fail "rotation succeeded although verification had to fail"
fi
grep -q "previous token was restored" <<<"$out" || fail "the rollback path did not run"
[[ "$(val SONARQUBE_TOKEN)" == "$old" ]] || fail "rollback did not restore the token"
[[ "$(login_of "$old")" == "mcp-agent" ]] || fail "old token unusable after rollback"
[[ ! -e .env.bak ]] || fail ".env.bak left behind after rollback"
[[ "$(agent_token_names | grep -c '^opencode-mcp-')" == "$before" ]] || fail "rollback left its new token behind"
bash tests/check-mcp.sh >/dev/null || fail "MCP is not running with the restored token"

echo "2/4 rotation with a stale token exported in the shell"
SONARQUBE_TOKEN=stale-bogus-value make generate-token >/dev/null 2>&1 || fail "rotation failed"
new=$(val SONARQUBE_TOKEN)
[[ "$new" != "$old" ]] || fail "token unchanged"
[[ "$(login_of "$new")" == "mcp-agent" ]] || fail "new token is not accepted"
[[ -z "$(login_of "$old")" ]] || fail "old token is still accepted"
[[ "$(login_of "$keep_admin")" == "admin" ]] || fail "an unrelated admin token was revoked"
[[ "$(login_of "$keep_agent")" == "mcp-agent" ]] || fail "a non-prefixed agent token was revoked"
names=$(agent_token_names)
[[ "$(grep -c '^opencode-mcp-' <<<"$names")" == "1" ]] || fail "expected exactly one opencode-mcp-* token"
grep -q "^keep-me-agent-$ts\$" <<<"$names" || fail "keep-me-agent token missing"
[[ "$(stat -f %Lp .env)" == "600" ]] || fail ".env not 600"
[[ ! -e .env.bak ]] || fail ".env.bak left behind"
bash tests/check-mcp.sh >/dev/null || fail "MCP is not running with the new token"

echo "3/4 token-env prints a command, not the value"
line=$(make -s token-env)
if grep -qF "$new" <<<"$line"; then fail "token-env printed the token"; fi
got=$( (unset SONARQUBE_TOKEN; eval "$line"; printf '%s' "${SONARQUBE_TOKEN:-}") | sum)
[[ "$got" == "$(printf '%s' "$new" | sum)" ]] || fail "the printed command does not export the token"

echo "4/4 rotation keeps an opted-in write mode"
SONARQUBE_READ_ONLY=false make start >/dev/null 2>&1 || fail "make start with writes enabled failed"
make generate-token >/dev/null 2>&1 || fail "rotation in write mode failed"
[[ "$(mcp_mode)" == "false" ]] || fail "rotation dropped the write-mode opt-in"
make start >/dev/null 2>&1 || fail "make start failed"
[[ "$(mcp_mode)" == "true" ]] || fail "plain make start did not return to read-only"

echo "rotation checks: OK (the token changed: run 'make token-env' and restart OpenCode)"
