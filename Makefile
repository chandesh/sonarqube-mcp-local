SHELL := /bin/bash
.DEFAULT_GOAL := up
.PHONY: test

test:
	@bash tests/check-compose.sh
	@bash tests/check-hygiene.sh
	@bash tests/check-sysctl.sh
