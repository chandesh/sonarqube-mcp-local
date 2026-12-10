#!/usr/bin/env bash
# Argument handling of scripts/scan.sh; it fails before contacting SonarQube, so the stack is untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $1"; exit 1; }
missing="scan-check-missing-$$"

# zsh leaves ~ unexpanded in `make scan DIR=~/x`, so the script must expand it
if out=$(bash scripts/scan.sh "~/$missing" 2>&1); then fail "a missing directory was accepted"; fi
grep -qF "$HOME/$missing" <<<"$out" || fail "a leading ~ was not expanded: $out"

if grep -nE 'DIR=~' README.md; then fail "README shows DIR=~, which zsh does not expand"; fi
echo "scan checks: OK"
