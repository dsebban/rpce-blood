BLOOD ?= blood
BANDAGE ?= $(shell command -v bandage 2>/dev/null || echo $(HOME)/.local/bin/bandage)
BIN ?= ./rpce-blood
DEBUG_BIN ?= ./rpce-blood-debug
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BANDAGE_BASE ?= origin/main
DOCKER ?= docker
DOCKER_IMAGE ?= rpce-blood:local
LLVM_PROFDATA ?= $(shell xcrun -f llvm-profdata 2>/dev/null || command -v llvm-profdata 2>/dev/null)

.PHONY: help check test lint bandage bandage-audit build build-pgo build-debug dogfood bench smoke parity tear verify install install-cli install-debug-cli uninstall-debug-cli debug-cli-status install-skills uninstall install-bandage docker-build docker-smoke clean

help:
	@printf '%s\n' \
		'Targets:' \
		'  make check                Typecheck and ownership-check workspace' \
		'  make lint                 Run blood lint on workspace packages (fails on non-advice warnings/errors)' \
		'  make test                 Run full Blood test suite' \
		'  make bandage              Run bandage dead-code, architecture, duplication, and complexity checks' \
		'  make bandage-audit        Run bandage audit against $(BANDAGE_BASE) (fails on new warnings/errors)' \
		'  make build                Build optimized release binary with full LTO ($(BIN))' \
		'  make build-pgo            Build $(BIN) with full LTO and PGO trained on smoke.sh' \
		'  make build-debug          Build isolated debug-flavor binary ($(DEBUG_BIN))' \
		'  make dogfood              Run the multi-workflow end-to-end test on $(DEBUG_BIN)' \
		'  make bench                Run Blood benchmark harness' \
		'  make smoke                Run end-to-end CLI and dual-era MCP stdio smoke tests' \
		'  make parity               Run 32-tool differential parity validator against rpce-cli (or standalone)' \
		'  make tear                 Run @anomaly/tear black-box model & concurrency suites' \
		'  make verify               Run check + lint + test + bandage + build + smoke + parity' \
		'  make install              Build and install rpce-blood to $(BINDIR)/rpce-blood' \
		'  make install-cli          Install rpce-blood + drop-in symlink $(BINDIR)/rpce-cli -> rpce-blood' \
		'  make install-debug-cli    Build and install isolated two-hop $(BINDIR)/rpce-blood-debug' \
		'  make uninstall-debug-cli  Uninstall $(BINDIR)/rpce-blood-debug (keeps debug state)' \
		'  make debug-cli-status     Show two-hop rpce-blood-debug symlink & target status' \
		'  make install-skills       Install global RepoPrompt MCP skills into ~/.agents/skills' \
		'  make uninstall            Remove installed $(BINDIR)/rpce-blood and $(BINDIR)/rpce-cli' \
		'  make install-bandage      Install pinned bandage binary into ~/.local/bin/bandage' \
		'  make docker-build         Build local Docker image ($(DOCKER_IMAGE))' \
		'  make docker-smoke         Smoke-test Docker image (--version, MCP 2026-07-28 & 2025-11-25)' \
		'  make clean                Remove compiled binary and temporary artifacts'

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
	$(BLOOD) build rp_cli.main --lto full --opt 3 -o "$(BIN)"

build-pgo:
	@set -eu; \
	if [ -z "$(LLVM_PROFDATA)" ]; then \
		printf 'build-pgo: llvm-profdata not found; set LLVM_PROFDATA\n' >&2; \
		exit 1; \
	fi; \
	tmp="$$(mktemp -d)"; \
	trap 'rm -rf "$$tmp"' EXIT; \
	$(BLOOD) build rp_cli.main --lto full --opt 3 --pgo generate="$$tmp/raw" -o "$$tmp/rpce-blood"; \
	./tools/ci/smoke.sh "$$tmp/rpce-blood"; \
	"$(LLVM_PROFDATA)" merge -o "$$tmp/rpce.profdata" "$$tmp"/raw/*.profraw; \
	$(BLOOD) build rp_cli.main --lto full --opt 3 --pgo use="$$tmp/rpce.profdata" -o "$(BIN)"

build-debug:
	$(BLOOD) build rp_cli.main --lto thin --opt 3 -o "$(DEBUG_BIN)"

dogfood: build-debug
	./tools/ci/dogfood-e2e.sh "$(DEBUG_BIN)"

bench:
	$(BLOOD) bench

smoke:
	./tools/ci/smoke.sh "$(BIN)"

parity:
	python3 ./tools/bench/verify_parity.py --blood-bin "$(BIN)"

tear:
	cd tools/tear && bun run test:all

verify: check lint test bandage build smoke parity

install: build
	install -d "$(BINDIR)"
	install -m 0755 "$(BIN)" "$(BINDIR)/rpce-blood"

install-cli: install
	ln -sfn rpce-blood "$(BINDIR)/rpce-cli"

install-debug-cli: build-debug
	RPCE_BLOOD_DEBUG_BIN="$(abspath $(DEBUG_BIN))" RPCE_BLOOD_DEBUG_PATH_LINK="$(BINDIR)/rpce-blood-debug" ./tools/ci/install-debug-cli.sh install

uninstall-debug-cli:
	RPCE_BLOOD_DEBUG_BIN="$(abspath $(DEBUG_BIN))" RPCE_BLOOD_DEBUG_PATH_LINK="$(BINDIR)/rpce-blood-debug" ./tools/ci/install-debug-cli.sh uninstall

debug-cli-status:
	RPCE_BLOOD_DEBUG_BIN="$(abspath $(DEBUG_BIN))" RPCE_BLOOD_DEBUG_PATH_LINK="$(BINDIR)/rpce-blood-debug" ./tools/ci/install-debug-cli.sh status

install-skills: build
	"$(BIN)" skills install --global --mcp --target agents

uninstall:
	rm -f "$(BINDIR)/rpce-blood" "$(BINDIR)/rpce-cli"

install-bandage:
	./tools/ci/install-bandage.sh

docker-build:
	$(DOCKER) build -t $(DOCKER_IMAGE) .

docker-smoke:
	@set -eu; \
	ver="$$($(DOCKER) run --rm $(DOCKER_IMAGE) --version)"; \
	printf '%s\n' "$$ver"; \
	printf '%s' "$$ver" | grep -q 'repoprompt-blood'; \
	modern="$$(printf '%s\n%s\n' \
		'{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}' \
		'{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}' \
		| $(DOCKER) run -i --rm -v "$(CURDIR):/workspace:ro" $(DOCKER_IMAGE) --backend headless)"; \
	printf '%s\n' "$$modern" | sed -n '1p' | jq -e '.id == 1 and .result.resultType == "complete" and (.result._meta["io.modelcontextprotocol/serverInfo"].name == "repoprompt-blood")' >/dev/null; \
	tool_count="$$(printf '%s\n' "$$modern" | sed -n '2p' | jq -r '.result.tools | length')"; \
	test "$$tool_count" -eq 32; \
	legacy="$$(printf '%s\n' \
		'{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"docker-smoke","version":"1.0"}}}' \
		| $(DOCKER) run -i --rm -v "$(CURDIR):/workspace:ro" $(DOCKER_IMAGE) --backend headless)"; \
	printf '%s\n' "$$legacy" | jq -e '.id == 3 and .result.protocolVersion == "2025-11-25" and .result.serverInfo.name == "repoprompt-blood"' >/dev/null; \
	printf 'docker-smoke: all checks passed (%s, %s tools)\n' "$(DOCKER_IMAGE)" "$$tool_count"

clean:
	rm -f "$(BIN)" *.o *.a
