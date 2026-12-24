SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

REPO_ROOT := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
BASH_SCRIPTS := $(shell cd "$(REPO_ROOT)" && find . -path ./.git -prune -o -path ./logs -prune -o -type f -name '*.sh' -print | sed 's|^\./||' | LC_ALL=C sort)

.PHONY: help check syntax shellcheck lint test test-libs test-vps test-dashboard test-router test-prune test-harden-ssh test-audit-apps test-fedora-flow parity install-hooks prune-logs

help:
	@printf '%s\n' \
	  'Offensive Box Setup validation and maintenance targets:' \
	  '' \
	  '  make check        Run syntax, ShellCheck, all helper tests, and parity' \
	  '  make lint         Run bash -n and ShellCheck only' \
	  '  make test         Run all helper tests (no sudo, no network, no writes outside temp)' \
	  '  make parity       Run scripts/check-parity.sh (non-strict)' \
	  '  make install-hooks  Use the tracked .githooks/pre-commit hook' \
	  '  make prune-logs   Dry-run the 30-day log retention helper' \
	  '  make prune-logs APPLY=1 [DAYS=N]  Delete expired logs'

check: syntax shellcheck test parity

syntax:
	@set -euo pipefail; \
	for f in $(BASH_SCRIPTS); do bash -n "$$f"; done; \
	printf 'bash -n: OK (%s scripts)\n' "$$(printf '%s\n' $(BASH_SCRIPTS) | wc -l)"

shellcheck:
	shellcheck -x -S warning $(BASH_SCRIPTS)
	@printf 'shellcheck: OK (%s scripts)\n' "$$(printf '%s\n' $(BASH_SCRIPTS) | wc -l)"

lint: syntax shellcheck

test: test-libs test-vps test-dashboard test-router test-prune test-harden-ssh test-audit-apps test-fedora-flow

test-libs:
	bash tests/test-libs.sh

test-vps:
	bash tests/test-vps-libs.sh

test-dashboard:
	bash tests/test-dashboard-libs.sh

test-router:
	PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s router -p 'test_*.py'

test-prune:
	bash tests/test-prune-logs.sh

test-harden-ssh:
	bash tests/test-harden-ssh.sh

test-audit-apps:
	bash tests/test-audit-apps.sh

test-fedora-flow:
	bash tests/test-fedora-flow.sh

parity:
	./scripts/check-parity.sh

install-hooks:
	git config core.hooksPath .githooks
	chmod +x .githooks/pre-commit
	@printf 'Installed hooks from .githooks (core.hooksPath)\n'

prune-logs:
	scripts/maintenance/prune-logs.sh $(if $(filter 1,$(APPLY)),,--dry-run) $(if $(DAYS),--days $(DAYS),)
