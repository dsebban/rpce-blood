#!/usr/bin/env bash
set -euo pipefail

# Install a pinned Blood compiler toolchain with SHA-256 verification.
# Avoids unpinned `curl | sh` by downloading the release archive, SHA256SUMS.txt,
# and version-tagged installer script, verifying the archive digest before running
# `install.sh --archive ... --checksums ...`.

BLOOD_VERSION="${BLOOD_VERSION:-0.0.22}"
BLOOD_REPO="${BLOOD_REPO:-anomalyco/blood}"
BLOOD_HOME="${BLOOD_HOME:-$HOME/.blood}"
BLOOD_SHA256="${BLOOD_SHA256:-}"

die() {
    printf 'install-blood: %s\n' "$*" >&2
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
    if [ "$ver" != "0.0.22" ]; then
        return 0
    fi
    case "$target" in
        linux-x86_64)
            printf '%s\n' "f2189452575967f00d754e8a9c67dc6a915f9d8e8110b65514dcf52547e20b7b"
            ;;
        linux-arm64)
            printf '%s\n' "2a40114ff137097ea3910351f8859762712af567d5d4387ccf92ed15071da468"
            ;;
        macos-arm64)
            printf '%s\n' "c25990eff1787df0a1be04a66173f5f46c32d0c9c90766ec3b28a70d6f17d5c4"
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

export_path() {
    local bin_dir="${BLOOD_HOME}/bin"
    export PATH="${bin_dir}:${PATH}"
    if [ -n "${GITHUB_PATH:-}" ]; then
        printf '%s\n' "$bin_dir" >> "$GITHUB_PATH"
    fi
}

main() {
    local target archive_name expected_sha
    target="$(detect_target)"
    archive_name="blood-${BLOOD_VERSION}-${target}.tar.gz"
    expected_sha="${BLOOD_SHA256:-$(default_sha256_for "$BLOOD_VERSION" "$target")}"

    if [ -x "${BLOOD_HOME}/bin/blood" ]; then
        local current_ver
        current_ver="$("${BLOOD_HOME}/bin/blood" --version 2>/dev/null || true)"
        case "$current_ver" in
            "blood ${BLOOD_VERSION}"*)
                printf 'install-blood: already installed (%s)\n' "$current_ver"
                export_path
                return 0
                ;;
        esac
    fi

    tmpdir="$(mktemp -d)"
    trap 'rm -rf "${tmpdir:-}"' EXIT

    local base_url="https://github.com/${BLOOD_REPO}/releases/download/v${BLOOD_VERSION}"
    local installer_url="https://raw.githubusercontent.com/${BLOOD_REPO}/v${BLOOD_VERSION}/tools/install/install.sh"

    local archive_path="${tmpdir}/${archive_name}"
    local sums_path="${tmpdir}/SHA256SUMS.txt"
    local installer_path="${tmpdir}/install.sh"

    printf 'install-blood: downloading Blood %s (%s)\n' "$BLOOD_VERSION" "$target"
    curl --compressed -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 2 \
        "${base_url}/${archive_name}" -o "$archive_path"
    curl --compressed -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 2 \
        "${base_url}/SHA256SUMS.txt" -o "$sums_path"
    curl --compressed -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 2 \
        "$installer_url" -o "$installer_path"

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

    [ -n "$sums_sha" ] || die "SHA256SUMS.txt does not contain an entry for ${archive_name}"
    [ "$actual_sha" = "$sums_sha" ] || die "checksum mismatch vs SHA256SUMS.txt for ${archive_name}: got ${actual_sha}, want ${sums_sha}"

    if [ -n "$expected_sha" ]; then
        local norm_expected
        norm_expected="$(printf '%s' "$expected_sha" | tr '[:upper:]' '[:lower:]')"
        [ "$actual_sha" = "$norm_expected" ] || die "pinned SHA-256 mismatch for ${archive_name}: got ${actual_sha}, want ${norm_expected}"
    fi

    printf 'install-blood: verified SHA-256 %s\n' "$actual_sha"

    sh "$installer_path" \
        --version "$BLOOD_VERSION" \
        --repo "$BLOOD_REPO" \
        --root "$BLOOD_HOME" \
        --archive "$archive_path" \
        --checksums "$sums_path"

    export_path
    "${BLOOD_HOME}/bin/blood" --version
}

main "$@"
