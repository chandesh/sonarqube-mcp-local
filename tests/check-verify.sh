#!/usr/bin/env bash
# verify.py on a project that exists but was never analysed, using a throwaway project.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $1"; exit 1; }
key=verify-probe-empty
out=$(mktemp)
cleanup() {
  printf 'user = "admin:%s"\ndata-urlencode = "project=%s"\n' "$(bash scripts/sonar.sh get SONAR_ADMIN_PASSWORD)" "$key" \
    | curl -sS -m 30 --config - -X POST -o /dev/null http://127.0.0.1:2500/api/projects/delete || true
  rm -f "$out"
}
trap cleanup EXIT
bash scripts/sonar.sh ensure-project "$key" "Verify probe" >/dev/null

# run_capped SECONDS ARGS... -> exit status of verify.py, or 124 when it ran longer than SECONDS
run_capped() {
  local cap=$1 pid i
  shift
  SONAR_PROJECT_KEY=$key python3 scripts/verify.py "$@" >"$out" 2>&1 &
  pid=$!
  for ((i = 0; i < cap * 2; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" && return 0 || return $?
    fi
    sleep 0.5
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  return 124
}

status=0; run_capped 40 || status=$?
[[ $status != 124 ]] || fail "verify kept waiting on a project that was never analysed"
[[ $status != 0 ]] || fail "verify passed on a project without any analysis"
grep -q "make demo" "$out" || fail "verify did not say how to fix it: $(tail -n1 "$out")"

status=0; run_capped 60 --connection || status=$?
[[ $status == 0 ]] || fail "--connection needs an analysis (exit $status): $(tail -n1 "$out")"
grep -q "issues:" "$out" && fail "--connection checked analysis results"

status=0; SONAR_PROJECT_KEY=no-such-project python3 scripts/verify.py --connection >"$out" 2>&1 || status=$?
[[ $status != 0 ]] || fail "--connection passed for a project the agent cannot see"
echo "verify checks: OK"
