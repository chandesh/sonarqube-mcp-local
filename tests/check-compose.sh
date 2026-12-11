#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Defaults are what is asserted, so ignore a write-mode opt-in exported in the caller's shell.
cfg=$(env -u SONARQUBE_READ_ONLY docker compose config --format json)
py() { python3 -c "$1" <<<"$cfg"; }
assert() { [[ "$2" == "$3" ]] || { echo "FAIL $1: '$2' != '$3'"; exit 1; }; }

assert 'services' "$(py 'import json,sys;print(",".join(sorted(json.load(sys.stdin)["services"])))')" 'db,mcp,sonarqube'
assert 'sonarqube image' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["image"])')" 'sonarqube:26.12.0.136340-community'
assert 'mcp image' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["image"])')" 'sonarsource/sonarqube-mcp:1.34.0.5518'
assert 'postgres image' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["db"]["image"])')" 'postgres:17'
assert 'db unpublished' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["db"].get("ports","<none>"))')" '<none>'
assert 'db volume target' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["db"]["volumes"][0]["target"])')" '/var/lib/postgresql/data'
assert 'db listen port' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["db"]["environment"]["PGPORT"])')" '2502'
assert 'sq jdbc url' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["environment"]["SONAR_JDBC_URL"])')" 'jdbc:postgresql://db:2502/sonar'
assert 'sq loopback' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["ports"][0]["host_ip"])')" '127.0.0.1'
assert 'mcp loopback' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["ports"][0]["host_ip"])')" '127.0.0.1'
assert 'sq host port' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["ports"][0]["published"])')" '2500'
assert 'mcp host port' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["ports"][0]["published"])')" '2501'
assert 'sq container port' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["ports"][0]["target"])')" '2500'
assert 'mcp container port' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["ports"][0]["target"])')" '2501'
assert 'sq listen port' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["environment"]["SONAR_WEB_PORT"])')" '2500'
assert 'mcp listen port' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["SONARQUBE_HTTP_PORT"])')" '2501'
assert 'mcp upstream url' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["SONARQUBE_URL"])')" 'http://sonarqube:2500'
assert 'mcp read-only' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["SONARQUBE_READ_ONLY"])')" 'true'
assert 'sq telemetry' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["sonarqube"]["environment"].get("SONAR_TELEMETRY_ENABLE"))')" 'false'
assert 'mcp heap cap' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"].get("JAVA_OPTS"))')" '-Xmx512m'
assert 'mcp telemetry' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["TELEMETRY_DISABLED"])')" 'true'
assert 'mcp transport' "$(py 'import json,sys;print(json.load(sys.stdin)["services"]["mcp"]["environment"]["SONARQUBE_TRANSPORT"])')" 'http'
echo "compose checks: OK"
