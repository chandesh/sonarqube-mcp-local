SHELL := /bin/bash
.DEFAULT_GOAL := up
.PHONY: up down reset open status logs demo scan verify generate-token token-env opencode test

up:
	@bash scripts/sysctl.sh
	@docker compose up -d db sonarqube
	@bash scripts/sonar.sh bootstrap
	@bash scripts/sonar.sh mcp-up
	@echo "SonarQube: http://127.0.0.1:2500 (admin password in .env; MCP user: mcp-agent)"
	@echo "MCP:       http://127.0.0.1:2501/mcp"

# Stops the containers; volumes (database, analyses) and .env are kept.
down:
	@docker compose down

# Deletes every volume and the generated credentials. Asks first; only "y" proceeds.
reset:
	@read -r -p "Delete ALL SonarQube data (projects, analyses, users, tokens) and .env? [y/N] " a; [[ "$$a" == "y" ]] || { echo "Aborted."; exit 1; }
	@docker compose down -v
	@rm -f .env .env.bak
	@echo "Removed. 'make up' starts from scratch with new credentials."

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
