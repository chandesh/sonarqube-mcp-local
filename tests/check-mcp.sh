#!/usr/bin/env bash
# Checks the running MCP service: reachable, and started with the token stored in .env
# (not a stale SONARQUBE_TOKEN exported in some shell). Only hashes are compared; nothing is printed.
set -euo pipefail
cd "$(dirname "$0")/.."
URL=http://127.0.0.1:2501
fail() { echo "FAIL: $1"; exit 1; }

cid=$(docker compose ps -q mcp)
[[ -n "$cid" ]] || fail "mcp service is not running"
curl -sf -m 5 "$URL/health" >/dev/null || fail "MCP /health not OK"
curl -sf -m 5 "$URL/info" | python3 -c 'import json,sys;assert json.load(sys.stdin)["version"]' \
  || fail "MCP /info has no version"

sum() { shasum -a 256 | cut -d' ' -f1; }
want=$(sed -n 's/^SONARQUBE_TOKEN=//p' .env | head -n1 | tr -d '\n' | sum)
have=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$cid" \
  | sed -n 's/^SONARQUBE_TOKEN=//p' | tr -d '\n' | sum)
[[ "$want" == "$have" ]] || fail "MCP container token differs from .env"
echo "mcp checks: OK"
