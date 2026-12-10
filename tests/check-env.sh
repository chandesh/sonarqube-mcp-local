#!/usr/bin/env bash
# Checks the generated .env and the agent user's effective permissions on the running instance.
# Secrets travel through curl configs on stdin and are never printed.
set -euo pipefail
cd "$(dirname "$0")/.."
URL=http://127.0.0.1:2500
fail() { echo "FAIL: $1"; exit 1; }
val() { sed -n "s/^$1=//p" .env | head -n1; }

[[ -f .env ]] || fail ".env missing"
[[ "$(stat -f %Lp .env)" == "600" ]] || fail ".env not 600"
for key in SONAR_ADMIN_PASSWORD SONAR_MCP_PASSWORD SONARQUBE_TOKEN; do
  [[ -n "$(val "$key")" ]] || fail "$key missing/empty"
done
[[ "$(val SONAR_MCP_USER)" == "mcp-agent" ]] || fail "agent user"
[[ "$(val SONAR_PROJECT_KEY)" == "vulnerability-scanner-demo" ]] || fail "project key"

# password policy: >=12 chars, upper, lower, digit, special
check_pw() {
  local pw=$1
  (( ${#pw} >= 12 )) && [[ "$pw" =~ [A-Z] ]] && [[ "$pw" =~ [a-z] ]] \
    && [[ "$pw" =~ [0-9] ]] && [[ "$pw" =~ [^A-Za-z0-9] ]]
}
check_pw "$(val SONAR_ADMIN_PASSWORD)" || fail "admin password policy"
check_pw "$(val SONAR_MCP_PASSWORD)" || fail "agent password policy"

# sq AUTH METHOD PATH -> prints "<http status> <body>"
sq() {
  printf 'user = "%s"\n' "$1" | curl -sS --config - -X "$2" -w '\n%{http_code}' "$URL$3" \
    | python3 -c 'import sys;b=sys.stdin.read().rsplit("\n",1);print(b[1],b[0])'
}
js() { python3 -c "import json,sys;d=json.loads(sys.stdin.read().split(' ',1)[1]);print($1)"; }
agent="$(val SONARQUBE_TOKEN):"
admin="admin:$(val SONAR_ADMIN_PASSWORD)"
key=$(val SONAR_PROJECT_KEY)

# default credentials must be gone
[[ "$(sq 'admin:admin' GET /api/authentication/validate | js 'd["valid"]')" == "False" ]] \
  || fail "default admin password still works"

# the token belongs to the agent, which effectively holds only Execute Analysis globally
me=$(sq "$agent" GET /api/users/current)
[[ "$(js 'd["login"]' <<<"$me")" == "mcp-agent" ]] || fail "token is not the agent user"
[[ "$(js '",".join(sorted(d["permissions"]["global"]))' <<<"$me")" == "scan" ]] \
  || fail "agent global permissions are not exactly 'scan'"
[[ "$(js '",".join(sorted(d["groups"]))' <<<"$me")" == "sonar-users" ]] || fail "agent group membership"

# behaviour: the agent cannot create projects
code=$(sq "$agent" POST "/api/projects/create?project=agent-must-not-create&name=x" | cut -d' ' -f1)
[[ "$code" == "403" ]] || fail "agent could call projects/create (HTTP $code)"

# demo project: private, agent has Browse only, sonar-users inherits nothing
[[ "$(sq "$admin" GET "/api/components/show?component=$key" | js 'd["component"]["visibility"]')" == "private" ]] \
  || fail "demo project is not private"
perms=$(sq "$admin" GET "/api/permissions/users?projectKey=$key&q=mcp-agent" \
  | js '",".join(sorted(p for u in d["users"] if u["login"]=="mcp-agent" for p in u["permissions"]))')
[[ "$perms" == "user" ]] || fail "agent project permissions are '$perms', expected 'user'"
gperms=$(sq "$admin" GET "/api/permissions/groups?projectKey=$key&q=sonar-users" \
  | js '",".join(sorted(p for g in d["groups"] if g["name"]=="sonar-users" for p in g["permissions"]))')
[[ -z "$gperms" ]] || fail "sonar-users has project permissions: $gperms"
# a server-side property (sonar.properties / env only), so it is visible in system info, not in api/settings
telemetry=$(sq "$admin" GET /api/system/info | js 'd["Settings"].get("sonar.telemetry.enable")')
[[ "$telemetry" == "false" ]] || fail "SonarQube telemetry is enabled: $telemetry"
echo "env checks: OK"
