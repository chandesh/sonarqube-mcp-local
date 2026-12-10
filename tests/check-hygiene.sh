#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! git check-ignore -q .env; then echo "FAIL: .env not ignored"; exit 1; fi
if git check-ignore -q .env.example; then echo "FAIL: .env.example ignored"; exit 1; fi
if ! git check-ignore -q .env.bak; then echo "FAIL: .env.bak not ignored"; exit 1; fi
if [[ ! -f .env.example ]]; then echo "FAIL: .env.example missing"; exit 1; fi
if [[ -f .env ]]; then
  mode=$(stat -f %Lp .env)
  if [[ "$mode" != "600" ]]; then echo "FAIL: .env mode $mode != 600"; exit 1; fi
fi
echo "hygiene checks: OK"
