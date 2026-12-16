#!/usr/bin/env bash
# Exercises scripts/sysctl.sh against a fake `docker`, so the real Docker VM is never changed.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
stub="$tmp/bin"; mkdir "$stub"
cat >"$stub/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${STUB_LOG:?}"
case "$*" in
  *"sysctl -n vm.max_map_count"*) echo "${STUB_VALUE:-100}" ;;
esac
EOF
chmod +x "$stub/docker"
real_before=$(docker run --rm alpine:3 sysctl -n vm.max_map_count)

# sufficient: no prompt, no privileged container
log1="$tmp/log1"; : >"$log1"
out=$(STUB_LOG="$log1" PATH="$stub:$PATH" scripts/sysctl.sh 524288)
if ! grep -q "ok" <<<"$out"; then echo "FAIL: expected ok"; exit 1; fi
if [[ -s "$log1" ]]; then echo "FAIL: sufficient value called docker"; exit 1; fi

# declined / non-interactive: non-zero, nothing applied
log2="$tmp/log2"; : >"$log2"
if STUB_LOG="$log2" PATH="$stub:$PATH" scripts/sysctl.sh 100 </dev/null >/dev/null 2>&1; then
  echo "FAIL: low value accepted without consent"; exit 1
fi
if [[ -s "$log2" ]]; then echo "FAIL: declined path called docker"; exit 1; fi

# consent: the privileged helper is invoked (recorded by the stub only)
log3="$tmp/log3"; : >"$log3"
ASSUME_YES=1 STUB_LOG="$log3" PATH="$stub:$PATH" scripts/sysctl.sh 100 >/dev/null
if ! grep -q "nsenter" "$log3"; then echo "FAIL: no apply recorded"; exit 1; fi

# probes the VM when no value is given
log5="$tmp/log5"; : >"$log5"
STUB_VALUE=524288 STUB_LOG="$log5" PATH="$stub:$PATH" scripts/sysctl.sh >/dev/null
if ! grep -q "sysctl -n vm.max_map_count" "$log5"; then echo "FAIL: value not probed"; exit 1; fi

# never lowers an already higher value
log4="$tmp/log4"; : >"$log4"
ASSUME_YES=1 STUB_LOG="$log4" PATH="$stub:$PATH" scripts/sysctl.sh 1048576 >/dev/null
if grep -q "nsenter" "$log4"; then echo "FAIL: touched a higher value"; exit 1; fi

# `make start` stops before touching the stack when the fix is declined
log6="$tmp/log6"; : >"$log6"
if STUB_VALUE=100 STUB_LOG="$log6" PATH="$stub:$PATH" make start </dev/null >/dev/null 2>&1; then
  echo "FAIL: make start continued after a declined fix"; exit 1
fi
if ! grep -q "sysctl -n vm.max_map_count" "$log6"; then echo "FAIL: make start did not probe"; exit 1; fi
if grep -q "compose" "$log6"; then echo "FAIL: make start started the stack after a declined fix"; exit 1; fi

real_after=$(docker run --rm alpine:3 sysctl -n vm.max_map_count)
if [[ "$real_before" != "$real_after" ]]; then echo "FAIL: test changed the real VM"; exit 1; fi
echo "sysctl checks: OK"
