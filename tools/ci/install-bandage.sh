#!/usr/bin/env bash
set -euo pipefail

# Build and install `bandage` from a pinned commit so CI and local developers
# run identical architectural, dead-code, duplication, and complexity checks.

BANDAGE_REPO="${BANDAGE_REPO:-https://github.com/anveld-dev/bandage.git}"
BANDAGE_COMMIT="${BANDAGE_COMMIT:-2ebdeb69a04d80cc66ac1bede258b6f5dc120fa0}"
BANDAGE_BIN="${BANDAGE_BIN:-$HOME/.local/bin/bandage}"

die() {
    printf 'install-bandage: %s\n' "$*" >&2
    exit 1
}

export_bin_dir() {
    local bin_dir
    bin_dir="$(dirname "$BANDAGE_BIN")"
    export PATH="${bin_dir}:${PATH}"
    if [ -n "${GITHUB_PATH:-}" ]; then
        printf '%s\n' "$bin_dir" >> "$GITHUB_PATH"
    fi
}

main() {
    local bin_dir stamp_file
    bin_dir="$(dirname "$BANDAGE_BIN")"
    stamp_file="${BANDAGE_BIN}.commit"

    if [ -x "$BANDAGE_BIN" ] && [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$BANDAGE_COMMIT" ]; then
        printf 'install-bandage: using cached %s (%s)\n' "$BANDAGE_BIN" "${BANDAGE_COMMIT:0:12}"
        export_bin_dir
        "$BANDAGE_BIN" --version
        return 0
    fi

    if ! command -v blood >/dev/null 2>&1; then
        if [ -x "$HOME/.blood/bin/blood" ]; then
            export PATH="$HOME/.blood/bin:$PATH"
        else
            die "blood compiler not found on PATH; run tools/ci/install-blood.sh first"
        fi
    fi

    command -v git >/dev/null 2>&1 || die "git not found on PATH"

    mkdir -p "$bin_dir"

    local tmpdir
    tmpdir="$(mktemp -d)"
    trap 'rm -rf "$tmpdir"' EXIT

    printf 'install-bandage: cloning %s at %s\n' "$BANDAGE_REPO" "${BANDAGE_COMMIT:0:12}"
    git init -q "$tmpdir/src"
    git -C "$tmpdir/src" remote add origin "$BANDAGE_REPO"
    git -C "$tmpdir/src" fetch --depth 1 origin "$BANDAGE_COMMIT"
    git -C "$tmpdir/src" checkout -q FETCH_HEAD

    local resolved
    resolved="$(git -C "$tmpdir/src" rev-parse HEAD)"
    [ "$resolved" = "$BANDAGE_COMMIT" ] || die "resolved commit ${resolved} != pinned ${BANDAGE_COMMIT}"

    local staged="${BANDAGE_BIN}.tmp.$$"
    (
        cd "$tmpdir/src"
        # bandage pins Blood 0.0.20 in package.blood; Blood 0.0.22 auto-fetches
        # that toolchain on demand into ~/.blood/toolchains/.
        blood pkg fetch
        blood build --release -o "$staged"
    )

    chmod +x "$staged"
    mv "$staged" "$BANDAGE_BIN"
    printf '%s\n' "$BANDAGE_COMMIT" > "$stamp_file"

    export_bin_dir
    printf 'install-bandage: installed %s\n' "$BANDAGE_BIN"
    "$BANDAGE_BIN" --version
}

main "$@"
