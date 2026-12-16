SHELL := /bin/bash
.DEFAULT_GOAL := start
.PHONY: help start stop restart reset open status logs demo scan verify generate-token token-env opencode test

help:
	@echo "Usage: make <command>   (bare 'make' runs start)"
	@echo
	@echo "Everyday"
	@echo "  start            Start the stack and provision credentials"
	@echo "  stop             Stop the containers; data and .env are kept"
	@echo "  restart          stop, then start; data is kept"
	@echo "  status           Container state, SonarQube status and MCP version"
	@echo "  logs             Follow logs (SERVICE=mcp|sonarqube|db; all when omitted)"
	@echo "  open             Open SonarQube in the browser"
	@echo
	@echo "Scanning"
	@echo "  demo             Scan the bundled sample into the demo project"
	@echo "  scan             Scan a directory: make scan DIR=/path [KEY=..] [NAME=..]"
	@echo "  verify           End-to-end check of SonarQube, the MCP server and findings"
	@echo
	@echo "Setup"
	@echo "  opencode         Add the MCP server to the global OpenCode config"
	@echo "  generate-token   Rotate the agent token"
	@echo "  token-env        Print the command that exports the token"
	@echo
	@echo "Maintenance"
	@echo "  reset            Delete all data and .env (asks first)"
	@echo "  test             Static and live checks of this repository"

start:
	@bash scripts/sysctl.sh
	@docker compose up -d db sonarqube
	@bash scripts/sonar.sh bootstrap
	@bash scripts/sonar.sh mcp-up
	@echo "SonarQube: http://127.0.0.1:2500 (admin password in .env; MCP user: mcp-agent)"
	@echo "MCP:       http://127.0.0.1:2501/mcp"

# Stops the containers; volumes (database, analyses) and .env are kept.
stop:
	@docker compose down

# Stops, then starts. Data is kept.
restart:
	@docker compose down
	@$(MAKE) --no-print-directory start

# Deletes every volume and the generated credentials. Asks first; only "y" proceeds.
reset:
	@read -r -p "Delete ALL SonarQube data (projects, analyses, users, tokens) and .env? [y/N] " a; [[ "$$a" == "y" ]] || { echo "Aborted."; exit 1; }
	@docker compose down -v
	@rm -f .env .env.bak
	@echo "Removed. 'make start' starts from scratch with new credentials."

open:
	@open http://127.0.0.1:2500

status:
	@docker compose ps
	@curl -s http://127.0.0.1:2500/api/system/status | python3 -c 'import json,sys;d=sys.stdin.read().strip();print("SonarQube:", json.loads(d)["status"] if d else "not answering yet")'
	@curl -s http://127.0.0.1:2501/info | python3 -c 'import json,sys;d=sys.stdin.read().strip();print("MCP:", json.loads(d)["version"] if d else "not answering yet")'

logs:
	@docker compose logs -f --tail=100 $(SERVICE)

demo:
	@bash scripts/scan.sh sample "$$(bash scripts/sonar.sh get SONAR_PROJECT_KEY)" "SonarQube MCP Local Demo"

scan:
	@test -n "$(DIR)" || { echo "usage: make scan DIR=/path/to/repo [KEY=...] [NAME=...]"; exit 1; }
	@bash scripts/scan.sh "$(DIR)" "$(KEY)" "$(NAME)"

verify:
	@python3 scripts/verify.py

generate-token:
	@bash scripts/sonar.sh rotate

# Prints the command to run (the shell that runs it reads .env); the token itself is never printed.
token-env:
	@echo 'export SONARQUBE_TOKEN=$$(sed -n "s/^SONARQUBE_TOKEN=//p" "$(CURDIR)/.env")'

opencode:
	@python3 scripts/opencode.py

test:
	@bash tests/check-compose.sh
	@bash tests/check-hygiene.sh
	@bash tests/check-sysctl.sh
	@bash tests/check-opencode.sh
	@bash tests/check-scan.sh
	@if [[ -f .env ]]; then bash tests/check-env.sh && bash tests/check-mcp.sh && bash tests/check-verify.sh; fi
	@bash tests/check-secrets.sh
