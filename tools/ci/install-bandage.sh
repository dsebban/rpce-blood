#!/usr/bin/env bash
set -euo pipefail

# Install a pinned `bandage` release archive from GitHub with SHA-256 verification
# so CI and local developers run identical architectural, dead-code, duplication,
# and complexity checks without compiling from source.

BANDAGE_VERSION="${BANDAGE_VERSION:-0.1.2}"
BANDAGE_REPO="${BANDAGE_REPO:-anveld-dev/bandage}"
BANDAGE_BIN="${BANDAGE_BIN:-$HOME/.local/bin/bandage}"
BANDAGE_SHA256="${BANDAGE_SHA256:-}"

die() {
    printf 'install-bandage: %s\n' "$*" >&2
    exit 1
}

detect_target() {
    local os arch
    os="$(uname -s)"
    arch="$(uname -m)"
    case "${os}:${arch}" in
        Linux:x86_64)
            printf '%s\n' "linux-x86_64"
            ;;
        Linux:aarch64|Linux:arm64)
            printf '%s\n' "linux-arm64"
            ;;
        Darwin:arm64)
            printf '%s\n' "macos-arm64"
            ;;
        *)
            die "unsupported host platform ${os}/${arch} (supported: linux-x86_64, linux-arm64, macos-arm64)"
            ;;
    esac
}

default_sha256_for() {
    local ver="$1"
    local target="$2"
    if [ "$ver" != "0.1.2" ]; then
        return 0
    fi
    case "$target" in
        linux-x86_64)
            printf '%s\n' "09efd6f4408c7a9888292c993a381c4e69b997b4be6cbd62038189fed4df1ac6"
            ;;
        linux-arm64)
            printf '%s\n' "a79d05c8516f639bf1131061358eba36dc58f828e29a6330120368ab8b6a559c"
            ;;
        macos-arm64)
            printf '%s\n' "68cd1f6108f15c3e53c8a990ac2605bf538c230a86ded5be074ca000713a4cab"
            ;;
    esac
}

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print tolower($1)}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print tolower($1)}'
    else
        die "neither sha256sum nor shasum found on PATH"
    fi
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
    local target archive_name expected_sha stamp_file
    target="$(detect_target)"
    archive_name="bandage-${target}.tar.gz"
    expected_sha="${BANDAGE_SHA256:-$(default_sha256_for "$BANDAGE_VERSION" "$target")}"
    stamp_file="${BANDAGE_BIN}.version"

    if [ -x "$BANDAGE_BIN" ]; then
        local current_ver
        current_ver="$("$BANDAGE_BIN" --version 2>/dev/null || true)"
        if [ "$current_ver" = "bandage ${BANDAGE_VERSION}" ] && [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$BANDAGE_VERSION" ]; then
            printf 'install-bandage: already installed (%s)\n' "$current_ver"
            export_bin_dir
            return 0
        fi
    fi

    mkdir -p "$(dirname "$BANDAGE_BIN")"
    tmpdir="$(mktemp -d)"
    trap 'rm -rf "${tmpdir:-}"' EXIT

    local base_url="https://github.com/${BANDAGE_REPO}/releases/download/v${BANDAGE_VERSION}"
    local archive_path="${tmpdir}/${archive_name}"
    local sums_path="${tmpdir}/SHA256SUMS"

    printf 'install-bandage: downloading bandage %s (%s)\n' "$BANDAGE_VERSION" "$target"
    curl --compressed -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 2 \
        "${base_url}/${archive_name}" -o "$archive_path"
    curl --compressed -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 2 \
        "${base_url}/SHA256SUMS" -o "$sums_path"

    local actual_sha sums_sha
    actual_sha="$(sha256_file "$archive_path")"
    sums_sha="$(awk -v name="$archive_name" '
        {
            f = $2
            sub(/^\*/, "", f)
            sub(/^.*\//, "", f)
            if (f == name) {
                print tolower($1)
                exit
            }
        }
    ' "$sums_path")"

    [ -n "$sums_sha" ] || die "SHA256SUMS does not contain an entry for ${archive_name}"
    [ "$actual_sha" = "$sums_sha" ] || die "checksum mismatch vs SHA256SUMS for ${archive_name}: got ${actual_sha}, want ${sums_sha}"

    if [ -n "$expected_sha" ]; then
        local norm_expected
        norm_expected="$(printf '%s' "$expected_sha" | tr '[:upper:]' '[:lower:]')"
        [ "$actual_sha" = "$norm_expected" ] || die "pinned SHA-256 mismatch for ${archive_name}: got ${actual_sha}, want ${norm_expected}"
    fi

    printf 'install-bandage: verified SHA-256 %s\n' "$actual_sha"

    mkdir -p "${tmpdir}/extract"
    tar -xzf "$archive_path" -C "${tmpdir}/extract"
    [ -x "${tmpdir}/extract/bandage" ] || die "archive ${archive_name} missing executable bandage"

    local staged="${BANDAGE_BIN}.tmp.$$"
    cp "${tmpdir}/extract/bandage" "$staged"
    chmod 0755 "$staged"
    mv "$staged" "$BANDAGE_BIN"
    printf '%s\n' "$BANDAGE_VERSION" > "$stamp_file"

    export_bin_dir
    "$BANDAGE_BIN" --version
}

main "$@"
