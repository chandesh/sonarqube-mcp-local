#!/usr/bin/env bash
# Provisions the local SonarQube: admin password, least-privilege agent user, projects, token.
# Secrets go to curl through a config on stdin; they are never printed or passed as arguments.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

SONAR_URL=http://127.0.0.1:2500
MCP_URL=http://127.0.0.1:2501
ENV_FILE=.env
AGENT=mcp-agent
TOKEN_PREFIX=opencode-mcp-
BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT

die() { echo "ERROR: $*" >&2; exit 1; }

env_get() {
  [[ -f $ENV_FILE ]] || return 0
  sed -n "s/^$1=//p" "$ENV_FILE" | head -n1
}

env_set() { # KEY VALUE
  local tmp
  tmp=$(mktemp "$ENV_FILE.XXXXXX")
  { if [[ -f $ENV_FILE ]]; then grep -v "^$1=" "$ENV_FILE" || true; fi; printf '%s=%s\n' "$1" "$2"; } >"$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$ENV_FILE"
}

# Escapes a value for a double-quoted curl config string (same rules as a JSON string).
cq() { local s=${1//\\/\\\\}; printf '%s' "${s//\"/\\\"}"; }

# api AUTH METHOD PATH [form k=v ...] -> prints the HTTP status; the response body lands in $BODY
api() {
  local auth=$1 method=$2 path=$3 kv
  shift 3
  {
    printf 'user = "%s"\n' "$(cq "$auth")"
    for kv in "$@"; do printf 'data-urlencode = "%s"\n' "$(cq "$kv")"; done
  } | curl -sS -o "$BODY" -w '%{http_code}' -X "$method" --config - "$SONAR_URL$path"
}

api_json() { # AUTH METHOD PATH JSON
  {
    printf 'user = "%s"\n' "$(cq "$1")"
    printf 'header = "Content-Type: application/json"\n'
    printf 'data = "%s"\n' "$(cq "$4")"
  } | curl -sS -o "$BODY" -w '%{http_code}' -X "$2" --config - "$SONAR_URL$3"
}

# json EXPR: evaluates a Python expression against the last response body (bound to d)
json() { python3 -c "import json,sys;d=json.load(open(sys.argv[1]));print($1)" "$BODY"; }

# must WHAT OK_CODES <api call...>: dies unless the call's status is one of OK_CODES
must() {
  local what=$1 ok=$2 status
  shift 2
  status=$("$@")
  [[ " $ok " == *" $status "* ]] || die "$what failed (HTTP $status): $(head -c 300 "$BODY")"
}

valid() { [[ $(api "$1" GET /api/authentication/validate) == 200 && $(json 'd["valid"]') == True ]]; }

whoami() {
  if [[ $(api "$1" GET /api/users/current) == 200 ]]; then json 'd.get("login","")'; fi
}

# SonarQube requires >= 12 chars with upper, lower, digit and special.
gen_password() { printf 'Aa1!%s' "$(openssl rand -hex 12)"; }

new_token_name() { printf '%s%s' "$TOKEN_PREFIX" "$(date -u +%Y%m%d%H%M%S)"; }

wait_for_up() {
  local i status=
  for i in $(seq 1 60); do
    status=$(curl -s -m 3 "$SONAR_URL/api/system/status" \
      | python3 -c 'import json,sys;print(json.load(sys.stdin).get("status",""))' 2>/dev/null || true)
    [[ $status == UP ]] && return 0
    sleep 5
  done
  die "SonarQube did not reach UP within 300s (last status: ${status:-unreachable}); see: make logs SERVICE=sonarqube"
}

ensure_admin_password() {
  local pw
  pw=$(env_get SONAR_ADMIN_PASSWORD)
  if [[ -z $pw ]] || ! valid "admin:$pw"; then
    valid "admin:admin" || die "Could not authenticate as admin. Open $SONAR_URL, set the admin password, put it in .env as SONAR_ADMIN_PASSWORD (chmod 600) and rerun."
    [[ -n $pw ]] || pw=$(gen_password)
    env_set SONAR_ADMIN_PASSWORD "$pw" # saved before the change so a failure cannot lose it
    must "change admin password" 204 api "admin:admin" POST /api/users/change_password \
      "login=admin" "previousPassword=admin" "password=$pw"
  fi
  ADMIN="admin:$pw"
}

# Every user is a member of sonar-users, so its defaults decide what a "non-admin" user can do.
# Move everything beyond Execute Analysis to sonar-administrators and make new projects private.
harden_defaults() {
  local tpl perm
  must "remove Create Projects from sonar-users" 204 api "$ADMIN" POST /api/permissions/remove_group \
    "groupName=sonar-users" "permission=provisioning"
  must "read permission templates" 200 api "$ADMIN" GET /api/permissions/search_templates
  tpl=$(json 'next(t["templateId"] for t in d["defaultTemplates"] if t["qualifier"]=="TRK")')
  for perm in user codeviewer issueadmin securityhotspotadmin; do
    must "grant $perm to sonar-administrators in the default template" 204 api "$ADMIN" POST \
      /api/permissions/add_group_to_template "templateId=$tpl" "groupName=sonar-administrators" "permission=$perm"
    must "remove $perm from sonar-users in the default template" 204 api "$ADMIN" POST \
      /api/permissions/remove_group_from_template "templateId=$tpl" "groupName=sonar-users" "permission=$perm"
  done
  must "make new projects private" 204 api "$ADMIN" POST /api/projects/update_default_visibility \
    "projectVisibility=private"
}

ensure_agent_user() {
  local pw
  pw=$(env_get SONAR_MCP_PASSWORD)
  must "look up $AGENT" 200 api "$ADMIN" GET "/api/v2/users-management/users?q=$AGENT"
  if [[ $(json "any(u['login']=='$AGENT' for u in d['users'])") != True ]]; then
    [[ -n $pw ]] || pw=$(gen_password)
    env_set SONAR_MCP_PASSWORD "$pw"
    must "create $AGENT" "200 201" api_json "$ADMIN" POST /api/v2/users-management/users \
      "$(printf '{"login":"%s","name":"MCP Agent","password":"%s"}' "$AGENT" "$(cq "$pw")")"
  elif [[ -z $pw ]] || ! valid "$AGENT:$pw"; then
    pw=$(gen_password)
    env_set SONAR_MCP_PASSWORD "$pw"
    must "reset $AGENT password" 204 api "$ADMIN" POST /api/users/change_password "login=$AGENT" "password=$pw"
  fi
  env_set SONAR_MCP_USER "$AGENT"
  must "grant Execute Analysis to $AGENT" 204 api "$ADMIN" POST /api/permissions/add_user \
    "login=$AGENT" "permission=scan"
  AGENT_AUTH="$AGENT:$pw"
}

ensure_project() { # KEY NAME
  local status
  [[ $1 =~ ^[A-Za-z0-9._:-]+$ ]] || die "invalid project key: $1"
  status=$(api "$ADMIN" GET "/api/components/show?component=$1")
  case $status in
    200) ;;
    404) must "create project $1" 200 api "$ADMIN" POST /api/projects/create \
      "project=$1" "name=$2" "visibility=private" ;;
    *) die "project lookup failed (HTTP $status)" ;;
  esac
  must "grant Browse on $1 to $AGENT" 204 api "$ADMIN" POST /api/permissions/add_user \
    "login=$AGENT" "permission=user" "projectKey=$1"
}

ensure_token() {
  local token
  token=$(env_get SONARQUBE_TOKEN)
  if [[ -n $token && $(whoami "$token:") == "$AGENT" ]]; then return 0; fi
  must "generate token" 200 api "$AGENT_AUTH" POST /api/user_tokens/generate "name=$(new_token_name)"
  env_set SONARQUBE_TOKEN "$(json 'd["token"]')"
}

# (Re)creates the mcp service with the token stored in .env. A SONARQUBE_TOKEN exported in the
# caller's shell would override .env in compose, so the value is always passed explicitly.
mcp_up() {
  local i
  SONARQUBE_TOKEN="$(env_get SONARQUBE_TOKEN)" docker compose up -d mcp
  for i in $(seq 1 60); do
    curl -sf -m 3 "$MCP_URL/health" >/dev/null && return 0
    sleep 2
  done
  echo "MCP did not become healthy; run: make logs SERVICE=mcp" >&2
  return 1
}

deployed_read_only() {
  local cid
  cid=$(docker compose ps -q mcp)
  [[ -n $cid ]] || return 0
  docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$cid" | sed -n 's/^SONARQUBE_READ_ONLY=//p'
}

# Swaps the agent token: new token first, verify the stack with it, then revoke the superseded
# opencode-mcp-* tokens. Tokens with any other name, and other users' tokens, are never touched.
rotate() {
  local name new names n out mode
  AGENT_AUTH="$AGENT:$(env_get SONAR_MCP_PASSWORD)"
  valid "$AGENT_AUTH" || die "cannot authenticate as $AGENT; run: make up"
  # a rotation must not change the deployed mode, e.g. silently drop a write opt-in
  mode=$(deployed_read_only)
  export SONARQUBE_READ_ONLY=${mode:-true}

  name=$(new_token_name)
  must "generate token" 200 api "$AGENT_AUTH" POST /api/user_tokens/generate "name=$name"
  new=$(json 'd["token"]')
  [[ $(whoami "$new:") == "$AGENT" ]] || die "the new token is not accepted"

  cp -p "$ENV_FILE" "$ENV_FILE.bak"
  env_set SONARQUBE_TOKEN "$new"
  # connection checks only: rotating a leaked token must not depend on a scan existing
  if ! { mcp_up >/dev/null 2>&1 && out=$(python3 scripts/verify.py --connection 2>&1); }; then
    mv "$ENV_FILE.bak" "$ENV_FILE"
    mcp_up >/dev/null 2>&1 || true
    api "$AGENT_AUTH" POST /api/user_tokens/revoke "name=$name" >/dev/null || true
    [[ -z ${out:-} ]] || echo "${out##*$'\n'}" >&2
    die "verification failed with the new token; the previous token was restored"
  fi

  must "list tokens" 200 api "$AGENT_AUTH" GET /api/user_tokens/search
  names=$(json '"\n".join(t["name"] for t in d["userTokens"])')
  while IFS= read -r n; do
    [[ $n == "$TOKEN_PREFIX"* && $n != "$name" ]] || continue
    must "revoke $n" 204 api "$AGENT_AUTH" POST /api/user_tokens/revoke "name=$n"
  done <<<"$names"
  rm -f "$ENV_FILE.bak"
  echo "Token rotated. Run 'make token-env', paste the printed line into your shell, then run"
  echo "'opencode service restart' from that shell (when no session is mid-task)."
}

bootstrap() {
  local key
  wait_for_up
  echo "SonarQube UP"
  ensure_admin_password
  harden_defaults
  ensure_agent_user
  key=$(env_get SONAR_PROJECT_KEY)
  key=${key:-vulnerability-scanner-demo}
  env_set SONAR_PROJECT_KEY "$key"
  ensure_project "$key" "Vulnerability Scanner Demo"
  ensure_token
  echo "agent: $AGENT"
  echo "project: $key"
  echo "token: provisioned"
}

case ${1:-} in
  get) env_get "${2:?usage: sonar.sh get KEY}" ;;
  bootstrap) bootstrap ;;
  mcp-up) mcp_up ;;
  rotate) rotate ;;
  ensure-project)
    ADMIN="admin:$(env_get SONAR_ADMIN_PASSWORD)"
    ensure_project "${2:?usage: sonar.sh ensure-project KEY [NAME]}" "${3:-$2}"
    ;;
  *) echo "usage: sonar.sh get KEY | bootstrap | mcp-up | rotate | ensure-project KEY [NAME]" >&2; exit 2 ;;
esac
