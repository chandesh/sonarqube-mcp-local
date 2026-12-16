#!/usr/bin/env bash
# Ensures the Docker VM's vm.max_map_count is high enough for SonarQube's embedded search.
# Usage: sysctl.sh [current-value]   (the argument skips probing Docker; used by tests)
set -euo pipefail
MIN=524288
IMAGE=alpine:3

current=${1:-$(docker run --rm "$IMAGE" sysctl -n vm.max_map_count)}

if (( current >= MIN )); then
  echo "vm.max_map_count=$current (ok, >= $MIN)"
  exit 0
fi

echo "vm.max_map_count=$current, SonarQube 26.x needs >= $MIN."
echo "The fix runs a privileged helper container (--privileged --pid=host)."
echo "It changes the Docker Desktop Linux VM and is lost when Docker Desktop restarts;"
echo "the next 'make start' re-applies it. It only raises the value, never lowers it."

if [[ "${ASSUME_YES:-}" != "1" ]]; then
  read -r -p "Apply now? [y/N] " answer || answer=n
  if [[ "$answer" != [yY] ]]; then
    echo "Skipped. Set vm.max_map_count=$MIN (or higher) in the Docker VM and rerun." >&2
    exit 1
  fi
fi

docker run --rm --privileged --pid=host "$IMAGE" \
  nsenter -t 1 -m -- sysctl -w "vm.max_map_count=$MIN" >/dev/null
echo "Applied."
