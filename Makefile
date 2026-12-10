SHELL := /bin/bash
.DEFAULT_GOAL := up
.PHONY: up status logs demo scan verify test

up:
	@bash scripts/sysctl.sh
	@docker compose up -d db sonarqube
	@bash scripts/sonar.sh bootstrap
	@# A SONARQUBE_TOKEN exported in the shell would override .env, so pass the .env value explicitly.
	@SONARQUBE_TOKEN="$$(bash scripts/sonar.sh get SONARQUBE_TOKEN)" docker compose up -d mcp
	@for i in $$(seq 1 60); do curl -sf -m 3 http://127.0.0.1:2501/health >/dev/null && break; sleep 2; done
	@curl -sf -m 3 http://127.0.0.1:2501/health >/dev/null || { echo "MCP unhealthy; run: make logs SERVICE=mcp"; exit 1; }
	@echo "SonarQube: http://127.0.0.1:2500 (admin password in .env; MCP user: mcp-agent)"
	@echo "MCP:       http://127.0.0.1:2501/mcp"

status:
	@docker compose ps
	@curl -s http://127.0.0.1:2500/api/system/status | python3 -c 'import json,sys;print("SonarQube:",json.load(sys.stdin)["status"])'
	@curl -s http://127.0.0.1:2501/info | python3 -c 'import json,sys;print("MCP:",json.load(sys.stdin)["version"])'

logs:
	@docker compose logs -f --tail=100 $(SERVICE)

demo:
	@bash scripts/scan.sh sample vulnerability-scanner-demo "Vulnerability Scanner Demo"

scan:
	@test -n "$(DIR)" || { echo "usage: make scan DIR=/path/to/repo [KEY=...] [NAME=...]"; exit 1; }
	@bash scripts/scan.sh "$(DIR)" "$(KEY)" "$(NAME)"

verify:
	@python3 scripts/verify.py

test:
	@bash tests/check-compose.sh
	@bash tests/check-hygiene.sh
	@bash tests/check-sysctl.sh
	@if [[ -f .env ]]; then bash tests/check-env.sh && bash tests/check-mcp.sh; fi
	@bash tests/check-secrets.sh
