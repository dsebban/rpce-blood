#!/usr/bin/env bash
set -euo pipefail

# Verified one-command installer for `rpce-blood` (+ drop-in `rpce-cli` symlink & optional skills).
#
# - Linux (`x86_64` / `arm64`): downloads the GitHub Release tarball + `SHA256SUMS.txt`,
#   verifies the exact SHA-256 digest (fails closed if missing or mismatched), and installs
#   directly into a directory on `$PATH` (or `$HOME/.local/bin`, updating shell rc if needed).
# - macOS (`arm64`): clones the tagged release source, installs the SHA-256-verified Blood
#   toolchain if needed, builds the optimized native release binary, and installs on `$PATH`.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/dsebban/rpce-blood/main/install.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/dsebban/rpce-blood/main/install.sh | bash -s -- --with-skills
#
# Flags / Env:
#   --version <vX.Y.Z>   Release tag to install (default: latest release, fallback v0.14.1)
#   --bin-dir <dir>      Target install directory (default: writable dir already on PATH, else ~/.local/bin)
#   --no-cli-symlink     Skip creating `rpce-cli -> rpce-blood` drop-in symlink
#   --with-skills        Also run `rpce-blood skills install --global --mcp --target agents`

REPO="${RPCE_BLOOD_REPO:-dsebban/rpce-blood}"
VERSION="${RPCE_BLOOD_VERSION:-}"
BIN_DIR="${RPCE_BLOOD_BIN_DIR:-}"
INSTALL_SYMLINK=1
INSTALL_SKILLS=0
TMPDIR_WORK=""

cleanup() {
    if [ -n "${TMPDIR_WORK:-}" ] && [ -d "${TMPDIR_WORK}" ]; then
        rm -rf "${TMPDIR_WORK}"
    fi
}
trap cleanup EXIT

die() {
    printf 'rpce-blood install: ERROR: %s\n' "$*" >&2
    exit 1
}

info() {
    printf '==> %s\n' "$*"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)
            [ $# -ge 2 ] || die "--version requires a tag (e.g. v0.14.1)"
            VERSION="$2"
            shift 2
            ;;
        --bin-dir)
            [ $# -ge 2 ] || die "--bin-dir requires a directory path"
            BIN_DIR="$2"
            shift 2
            ;;
        --no-cli-symlink)
            INSTALL_SYMLINK=0
            shift
            ;;
        --with-skills)
            INSTALL_SKILLS=1
            shift
            ;;
        -h|--help)
            sed -n '3,20p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            die "unknown flag '$1' (pass --help for usage)"
            ;;
    esac
done

choose_bin_dir() {
    if [ -n "$BIN_DIR" ]; then
        printf '%s\n' "$BIN_DIR"
        return 0
    fi
    # Prefer user-writable directories that are ALREADY in $PATH!
    for candidate in "${HOME}/.local/bin" "${HOME}/bin" "/usr/local/bin"; do
        case ":${PATH}:" in
            *":${candidate}:"*)
                if [ -d "$candidate" ] && [ -w "$candidate" ]; then
                    printf '%s\n' "$candidate"
                    return 0
                fi
                if [ ! -e "$candidate" ] && mkdir -p "$candidate" 2>/dev/null; then
                    printf '%s\n' "$candidate"
                    return 0
                fi
                ;;
        esac
    done
    # Default to XDG standard ~/.local/bin
    printf '%s\n' "${HOME}/.local/bin"
}

ensure_on_path() {
    local dir="$1"
    case ":${PATH}:" in
        *":${dir}:"*)
            return 0
            ;;
    esac
    local line="export PATH=\"${dir}:\$PATH\""
    for rc in "${HOME}/.zshrc" "${HOME}/.bashrc" "${HOME}/.profile"; do
        if [ -f "$rc" ]; then
            if ! grep -Fq "$dir" "$rc" 2>/dev/null; then
                printf '\n# Added by rpce-blood installer\n%s\n' "$line" >> "$rc"
                info "Added ${dir} to PATH in ${rc}"
            fi
        fi
    done
    export PATH="${dir}:${PATH}"
}

resolve_latest_tag() {
    if [ -n "$VERSION" ]; then
        printf '%s\n' "$VERSION"
        return 0
    fi
    local tag=""
    tag="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 || true)"
    if [ -z "$tag" ]; then
        tag="v0.14.1"
    fi
    printf '%s\n' "$tag"
}

verify_sha256_strict() {
    local archive="$1"
    local sums_file="$2"
    local line=""
    line="$(grep -F "  ${archive}" "$sums_file" || true)"
    [ -n "$line" ] || die "archive '${archive}' is missing from SHA256SUMS.txt"
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s\n' "$line" | sha256sum -c -
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s\n' "$line" | shasum -a 256 -c -
    else
        die "neither sha256sum nor shasum found on PATH"
    fi
}

install_binary_into_dir() {
    local src_bin="$1"
    local dest_dir="$2"
    mkdir -p "$dest_dir"
    install -m 0755 "$src_bin" "${dest_dir}/rpce-blood"
    if [ "$INSTALL_SYMLINK" -eq 1 ]; then
        ln -sfn rpce-blood "${dest_dir}/rpce-cli"
        info "Installed ${dest_dir}/rpce-blood and drop-in symlink ${dest_dir}/rpce-cli -> rpce-blood"
    else
        info "Installed ${dest_dir}/rpce-blood"
    fi
}

main() {
    local os arch tag dest_dir
    os="$(uname -s)"
    arch="$(uname -m)"
    tag="$(resolve_latest_tag)"
    dest_dir="$(choose_bin_dir)"
    TMPDIR_WORK="$(mktemp -d)"

    case "${os}:${arch}" in
        Linux:x86_64|Linux:aarch64|Linux:arm64)
            local target="linux-x86_64"
            if [ "$arch" = "aarch64" ] || [ "$arch" = "arm64" ]; then
                target="linux-arm64"
            fi
            local archive="rpce-blood-${tag}-${target}.tar.gz"
            local base_url="https://github.com/${REPO}/releases/download/${tag}"
            info "Downloading ${archive} and SHA256SUMS.txt (${tag})..."
            (
                cd "$TMPDIR_WORK"
                curl -fsSLO "${base_url}/${archive}"
                curl -fsSLO "${base_url}/SHA256SUMS.txt"
                verify_sha256_strict "$archive" "SHA256SUMS.txt"
                tar -xzf "$archive" rpce-blood
            )
            install_binary_into_dir "${TMPDIR_WORK}/rpce-blood" "$dest_dir"
            ;;
        Darwin:arm64)
            info "Building native macOS arm64 binary from ${REPO}@${tag}..."
            command -v git >/dev/null 2>&1 || die "git is required on macOS to build from source"
            git clone --depth 1 --branch "$tag" "https://github.com/${REPO}.git" "${TMPDIR_WORK}/src"
            (
                cd "${TMPDIR_WORK}/src"
                if ! command -v blood >/dev/null 2>&1 && [ ! -x "${HOME}/.blood/bin/blood" ]; then
                    ./tools/ci/install-blood.sh
                fi
                export PATH="${HOME}/.blood/bin:${PATH}"
                blood pkg fetch
                blood build rp_cli.main --lto thin --opt 3 -o ./rpce-blood
            )
            install_binary_into_dir "${TMPDIR_WORK}/src/rpce-blood" "$dest_dir"
            ;;
        *)
            die "unsupported platform ${os}/${arch} (supported: Linux x86_64/arm64, macOS arm64)"
            ;;
    esac

    ensure_on_path "$dest_dir"

    if [ "$INSTALL_SKILLS" -eq 1 ]; then
        info "Installing global RepoPrompt MCP workflow skills into ~/.agents/skills..."
        "${dest_dir}/rpce-blood" skills install --global --mcp --target agents
    fi

    info "Verifying installation:"
    "${dest_dir}/rpce-blood" --version
}

main "$@"
