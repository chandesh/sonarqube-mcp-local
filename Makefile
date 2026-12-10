SHELL := /bin/bash
.DEFAULT_GOAL := up
.PHONY: up status logs test

up:
	@bash scripts/sysctl.sh
	@docker compose up -d db sonarqube
	@bash scripts/sonar.sh bootstrap
	@echo "SonarQube: http://127.0.0.1:2500 (admin password in .env; MCP user: mcp-agent)"

status:
	@docker compose ps
	@curl -s http://127.0.0.1:2500/api/system/status | python3 -c 'import json,sys;print("SonarQube:",json.load(sys.stdin)["status"])'

logs:
	@docker compose logs -f --tail=100 $(SERVICE)

test:
	@bash tests/check-compose.sh
	@bash tests/check-hygiene.sh
	@bash tests/check-sysctl.sh
	@if [[ -f .env ]]; then bash tests/check-env.sh; fi
