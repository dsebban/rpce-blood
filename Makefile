BLOOD ?= blood
BANDAGE ?= $(shell command -v bandage 2>/dev/null || echo $(HOME)/.local/bin/bandage)
BIN ?= ./rpce-blood
BANDAGE_BASE ?= origin/main

.PHONY: help check test lint bandage bandage-audit build bench smoke verify install-bandage clean

help:
	@printf '%s\n' \
		'Targets:' \
		'  make check            Typecheck and ownership-check workspace' \
		'  make lint             Run blood lint on workspace packages (fails on non-advice warnings/errors)' \
		'  make test             Run full Blood test suite' \
		'  make bandage          Run bandage dead-code, architecture, duplication, and complexity checks' \
		'  make bandage-audit    Run bandage audit against $(BANDAGE_BASE) (fails on new warnings/errors)' \
		'  make build            Build optimized release binary ($(BIN))' \
		'  make bench            Run Blood benchmark harness' \
		'  make smoke            Run end-to-end CLI and dual-era MCP stdio smoke tests' \
		'  make verify           Run check + lint + test + bandage + build + smoke' \
		'  make install-bandage  Install pinned bandage binary into ~/.local/bin/bandage' \
		'  make clean            Remove compiled binary and temporary artifacts'

check:
	$(BLOOD) check

lint:
	@set -eu; \
	out="$$($(BLOOD) lint cli pkg 2>&1)"; \
	printf '%s\n' "$$out"; \
	if printf '%s\n' "$$out" | grep -E ': (warning|error) ' >/dev/null; then \
		printf '\nlint: workspace has non-advice warnings or errors\n' >&2; \
		exit 1; \
	fi

test:
	$(BLOOD) test

bandage:
	@if [ ! -x "$(BANDAGE)" ]; then \
		printf 'bandage not found at %s — run `make install-bandage` first\n' "$(BANDAGE)" >&2; \
		exit 1; \
	fi
	$(BANDAGE) --format human

bandage-audit:
	@if [ ! -x "$(BANDAGE)" ]; then \
		printf 'bandage not found at %s — run `make install-bandage` first\n' "$(BANDAGE)" >&2; \
		exit 1; \
	fi
	$(BANDAGE) audit --base "$(BANDAGE_BASE)" --format human --fail-on warn

build:
	$(BLOOD) build rp_cli.main --lto thin --opt 3 -o $(BIN)

bench:
	$(BLOOD) bench

smoke:
	./tools/ci/smoke.sh $(BIN)

verify: check lint test bandage build smoke

install-bandage:
	./tools/ci/install-bandage.sh

clean:
	rm -f $(BIN) $(BIN)-* *.o *.a
