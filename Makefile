.PHONY: check help

help:
	@echo "Targets:"
	@echo "  make check    Syntax-check and shellcheck scripts"

check:
	./scripts/check.sh
