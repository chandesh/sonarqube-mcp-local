#!/usr/bin/env bash
# Scans a directory with the official scanner image.
# The admin account provisions the (private) project and grants Browse to the agent; the scan
# itself runs with the agent token, passed through the environment (never as an argument).
# Usage: scan.sh DIR [KEY] [NAME]
set -euo pipefail
dir=${1:?usage: scan.sh DIR [KEY] [NAME]}
dir=${dir/#\~/$HOME} # zsh leaves ~ unexpanded in `make scan DIR=~/x`
dir=$(cd "$dir" && pwd)
cd "$(dirname "$0")/.."

prop() { sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$dir/sonar-project.properties" | head -n1 | sed 's/[[:space:]]*$//'; }

args=()
if [[ -f "$dir/sonar-project.properties" ]]; then
  # The repository's own configuration wins; only the server and token are overridden below.
  key=$(prop 'sonar\.projectKey')
  [[ -n $key ]] || { echo "ERROR: $dir/sonar-project.properties has no sonar.projectKey" >&2; exit 1; }
  name=$(prop 'sonar\.projectName')
  name=${name:-$key}
else
  base=$(basename "$dir")
  key=${2:-$(printf '%s' "$base" | tr -c 'A-Za-z0-9._:-' '-')}
  name=${3:-$base}
  args=("-Dsonar.projectKey=$key" "-Dsonar.projectName=$name" "-Dsonar.sources=.")
fi

bash scripts/sonar.sh ensure-project "$key" "$name"

SONAR_TOKEN="$(bash scripts/sonar.sh get SONARQUBE_TOKEN)" \
  docker run --rm -v "$dir:/usr/src:ro" -w /usr/src \
  --add-host=host.docker.internal:host-gateway \
  -e SONAR_TOKEN \
  sonarsource/sonar-scanner-cli:12.5 \
  -Dsonar.host.url=http://host.docker.internal:2500 \
  -Dsonar.working.directory=/tmp/sonar-work \
  ${args[@]+"${args[@]}"}
