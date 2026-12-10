#!/usr/bin/env bash
# Exercises scripts/opencode.py against copies of a commented fixture; the real config is never touched.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1"; exit 1; }
patch() { OPENCODE_CONFIG="$1" python3 scripts/opencode.py; }
sum() { shasum -a 256 "$1" | cut -d' ' -f1; }
# rejected CONTENT WHAT: the script must exit non-zero and leave the file byte-identical
rejected() {
  local file="$tmp/rejected.json" before
  printf '%s' "$1" >"$file"
  before=$(sum "$file")
  if patch "$file" >/dev/null 2>&1; then fail "$2 was accepted"; fi
  [[ "$before" == "$(sum "$file")" ]] || fail "$2: file modified although the patch was refused"
}

cfg="$tmp/opencode.json"
cp tests/fixtures/opencode.jsonc "$cfg"
chmod 600 "$cfg"
patch "$cfg" >/dev/null || fail "patch failed on the fixture"
first=$(sum "$cfg")
patch "$cfg" | grep -q "already configured" || fail "second run did not report 'already configured'"
[[ "$first" == "$(sum "$cfg")" ]] || fail "second run changed the file"
[[ "$(ls "$tmp" | grep -c 'bak_sonarqube_')" == "1" ]] || fail "expected exactly one backup"
[[ "$(stat -f %Lp "$cfg")" == "600" ]] || fail "file mode not preserved"

# nothing existing was removed or changed: every original line is still there, in order
if diff tests/fixtures/opencode.jsonc "$cfg" | grep -q '^[<|]'; then fail "existing lines were changed or removed"; fi
grep -q '// "sonarqube": {' "$cfg" || fail "commented-out entry lost"
[[ "$(grep -cE '^[[:space:]]*"sonarqube"[[:space:]]*:' "$cfg")" == "1" ]] || fail "expected exactly one live sonarqube entry"

# the result parses, the entry is exact, it sits under mcp.servers and the decoy is untouched
python3 - "$cfg" <<'EOF' || fail "patched config is not the expected JSON"
import sys
sys.path.insert(0, "scripts")
import opencode
cfg = opencode.parse(open(sys.argv[1]).read())
servers = cfg["mcp"]["servers"]
assert servers["sonarqube"] == {
    "type": "remote",
    "url": "http://127.0.0.1:2501/mcp",
    "headers": {"Authorization": "Bearer {env:SONARQUBE_TOKEN}"},
    "oauth": False,
}, servers["sonarqube"]
assert set(servers) == {"example-remote", "example-local", "sonarqube"}, set(servers)
assert cfg["lsp"]["servers"] == {"decoy": {"note": "a servers key outside mcp must be ignored"}}
EOF

# an empty (multi-line) servers object works too
empty="$tmp/empty.json"
printf '{\n  "mcp": {\n    "servers": {\n    }\n  }\n}\n' >"$empty"
patch "$empty" >/dev/null || fail "patch failed on an empty servers object"
python3 -c 'import json,sys;assert list(json.load(open(sys.argv[1]))["mcp"]["servers"])==["sonarqube"]' "$empty" \
  || fail "empty servers object not patched into valid JSON"

rejected '{ "mcp": {} }' "a config without mcp.servers"
rejected '{ "share": "disabled" }' "a config without mcp"
rejected '{ "mcp": { "servers": {} } }' "an inline servers object"
rejected '{ "mcp": { "servers": {' "invalid JSON"
if OPENCODE_CONFIG="$tmp/missing.json" python3 scripts/opencode.py >/dev/null 2>&1; then fail "a missing file was accepted"; fi
echo "opencode checks: OK"
