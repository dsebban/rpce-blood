#!/usr/bin/env bash
set -euo pipefail

# Managed two-hop installer for `rpce-blood-debug` (mirroring RepoPrompt CE's `rpce-cli-debug`):
#
#   $PATH_LINK (~/.local/bin/rpce-blood-debug)
#     -> $USER_LINK (~/.local/share/repoprompt-ce-debug/bin/rpce-blood-debug)
#       -> $DEBUG_BIN (<repo>/rpce-blood-debug)
#
# Invoking `rpce-blood-debug` sets `argv[0]` basename to `rpce-blood-debug`, which automatically
# activates `debug` flavor (`~/.local/share/repoprompt-ce-debug`) so local dogfooding and testing
# never touch production `~/.local/share/repoprompt-ce` workspaces, settings, or sessions.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEBUG_BIN="${RPCE_BLOOD_DEBUG_BIN:-$ROOT_DIR/rpce-blood-debug}"
USER_LINK="${RPCE_BLOOD_DEBUG_USER_LINK:-$HOME/.local/share/repoprompt-ce-debug/bin/rpce-blood-debug}"
MARKER_FILE="$(dirname "$USER_LINK")/.rpce-blood-debug.managed"
LOCK_DIR="$(dirname "$(dirname "$USER_LINK")")/.rpce-blood-debug.install.lock"
LOCK_HELD=0
PATH_LINK="${RPCE_BLOOD_DEBUG_PATH_LINK:-${REPOPROMPT_DEBUG_CLI_INSTALL_PATH:-$HOME/.local/bin/rpce-blood-debug}}"
INSTALL_DIR="$(dirname "$PATH_LINK")"
COMMAND_NAME="$(basename "$PATH_LINK")"

ACTION="status"
BUILD_FIRST=0

if (( $# > 0 )) && [[ "${1:-}" != --* ]]; then
    ACTION="$1"
    shift
fi

while (( $# > 0 )); do
    case "$1" in
        --build) BUILD_FIRST=1 ;;
        --help|-h)
            cat <<EOF
Usage: $0 [status|install|uninstall] [--build]

Manages the isolated RepoPrompt Blood debug CLI two-hop symlink chain:
  $PATH_LINK
    -> $USER_LINK
      -> $DEBUG_BIN

Options:
  --build   Compile $DEBUG_BIN via 'make build-debug' before installing.
EOF
            exit 0
            ;;
        *)
            printf 'ERROR: Unknown option: %s\n' "$1" >&2
            exit 2
            ;;
    esac
    shift
done

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

release_install_lock() {
    if (( LOCK_HELD )); then
        rmdir "$LOCK_DIR" 2>/dev/null || true
        LOCK_HELD=0
    fi
}
trap release_install_lock EXIT

acquire_install_lock() {
    mkdir -p "$(dirname "$LOCK_DIR")"
    local attempt=0
    while ! mkdir "$LOCK_DIR" 2>/dev/null; do
        attempt=$((attempt + 1))
        if (( attempt >= 100 )); then
            fail "Timed out waiting for install lock at $LOCK_DIR"
        fi
        sleep 0.05
    done
    LOCK_HELD=1
}

validate_paths() {
    case "$COMMAND_NAME" in
        *-debug|*_debug) ;;
        *) fail "PATH_LINK basename '$COMMAND_NAME' must end in '-debug' or '_debug' for automatic debug flavor isolation" ;;
    esac
    [[ "$DEBUG_BIN" == /* ]] || fail "RPCE_BLOOD_DEBUG_BIN must be an absolute path: $DEBUG_BIN"
    [[ "$USER_LINK" == /* ]] || fail "RPCE_BLOOD_DEBUG_USER_LINK must be an absolute path: $USER_LINK"
    [[ "$PATH_LINK" == /* ]] || fail "RPCE_BLOOD_DEBUG_PATH_LINK must be an absolute path: $PATH_LINK"
}

is_managed_user_link() {
    local link_path="${1:-$USER_LINK}"
    [[ -L "$link_path" ]] || return 1
    local target
    target="$(readlink "$link_path" 2>/dev/null || true)"
    [[ -n "$target" ]] || return 1
    if [[ "$target" == "$DEBUG_BIN" ]]; then
        return 0
    fi
    if [[ -f "$MARKER_FILE" ]] && grep -Fxq "$target" "$MARKER_FILE" 2>/dev/null; then
        return 0
    fi
    return 1
}

is_managed_path_link() {
    local link_path="${1:-$PATH_LINK}"
    [[ -L "$link_path" ]] || return 1
    local target
    target="$(readlink "$link_path" 2>/dev/null || true)"
    [[ "$target" == "$USER_LINK" ]]
}

atomic_symlink_replace() {
    local target="$1"
    local dest="$2"
    local dir base tmp
    dir="$(dirname "$dest")"
    base="$(basename "$dest")"
    mkdir -p "$dir"
    tmp="${dir}/.${base}.$$.$RANDOM.tmp"
    ln -s "$target" "$tmp"
    mv -f "$tmp" "$dest"
}

record_marker_targets() {
    local dir tmp
    dir="$(dirname "$MARKER_FILE")"
    mkdir -p "$dir"
    tmp="${dir}/.rpce-blood-debug.managed.$$.$RANDOM.tmp"
    {
        for item in "$@"; do
            [[ -n "$item" ]] && printf '%s\n' "$item"
        done
    } | awk '!seen[$0]++' > "$tmp"
    mv -f "$tmp" "$MARKER_FILE"
}

do_install() {
    validate_paths

    if (( BUILD_FIRST )); then
        export PATH="$HOME/.blood/bin:$PATH"
        make -C "$ROOT_DIR" build-debug DEBUG_BIN="$DEBUG_BIN"
    fi

    [[ -f "$DEBUG_BIN" && -x "$DEBUG_BIN" ]] || fail "Debug binary not found or not executable at '$DEBUG_BIN' (run 'make install-debug-cli' or pass '--build')"

    acquire_install_lock

    # Pre-flight ownership checks on BOTH hops before mutating anything!
    if [[ -e "$USER_LINK" || -L "$USER_LINK" ]]; then
        is_managed_user_link "$USER_LINK" || fail "Refusing to overwrite unmanaged file/symlink at $USER_LINK"
    fi
    if [[ -e "$PATH_LINK" || -L "$PATH_LINK" ]]; then
        is_managed_path_link "$PATH_LINK" || fail "Refusing to overwrite unmanaged file/symlink at $PATH_LINK"
    fi

    local prev_target=""
    if [[ -L "$USER_LINK" ]]; then
        prev_target="$(readlink "$USER_LINK" 2>/dev/null || true)"
    fi

    record_marker_targets "$prev_target" "$DEBUG_BIN"
    atomic_symlink_replace "$DEBUG_BIN" "$USER_LINK"
    atomic_symlink_replace "$USER_LINK" "$PATH_LINK"
    record_marker_targets "$DEBUG_BIN"

    printf 'Installed: %s -> %s -> %s\n' "$PATH_LINK" "$USER_LINK" "$DEBUG_BIN"
    "$PATH_LINK" --version
}

do_uninstall() {
    validate_paths
    acquire_install_lock

    if [[ -e "$PATH_LINK" || -L "$PATH_LINK" ]]; then
        is_managed_path_link "$PATH_LINK" || fail "Refusing to remove unmanaged file/symlink at $PATH_LINK"
    fi
    if [[ -e "$USER_LINK" || -L "$USER_LINK" ]]; then
        is_managed_user_link "$USER_LINK" || fail "Refusing to remove unmanaged file/symlink at $USER_LINK"
    fi

    local removed_any=0
    if [[ -L "$PATH_LINK" ]]; then
        rm -f "$PATH_LINK"
        printf 'Removed: %s\n' "$PATH_LINK"
        removed_any=1
    fi
    if [[ -L "$USER_LINK" ]]; then
        rm -f "$USER_LINK"
        printf 'Removed: %s\n' "$USER_LINK"
        removed_any=1
    fi
    rm -f "$MARKER_FILE"
    rmdir "$(dirname "$USER_LINK")" 2>/dev/null || true

    if (( ! removed_any )); then
        printf '%s is not installed.\n' "$COMMAND_NAME"
    fi
}

do_status() {
    validate_paths
    printf 'RepoPrompt Blood debug CLI status\n'

    local bin_ok=0 user_state="absent" path_state="absent" overall="not-installed"
    if [[ -f "$DEBUG_BIN" && -x "$DEBUG_BIN" ]]; then
        printf '  Debug binary:      OK (%s)\n' "$DEBUG_BIN"
        bin_ok=1
    else
        printf '  Debug binary:      missing (%s)\n' "$DEBUG_BIN"
    fi

    if [[ -L "$USER_LINK" ]]; then
        local utarget
        utarget="$(readlink "$USER_LINK" 2>/dev/null || true)"
        if is_managed_user_link "$USER_LINK"; then
            if [[ -x "$USER_LINK" ]]; then
                user_state="managed"
                printf '  User-space link:   OK (%s -> %s)\n' "$USER_LINK" "$utarget"
            else
                user_state="dangling"
                printf '  User-space link:   dangling (%s -> %s)\n' "$USER_LINK" "$utarget"
            fi
        else
            user_state="foreign"
            printf '  User-space link:   foreign symlink (%s -> %s)\n' "$USER_LINK" "$utarget"
        fi
    elif [[ -e "$USER_LINK" ]]; then
        user_state="foreign"
        printf '  User-space link:   foreign file (%s)\n' "$USER_LINK"
    else
        printf '  User-space link:   absent (%s)\n' "$USER_LINK"
    fi

    if [[ -L "$PATH_LINK" ]]; then
        local ptarget
        ptarget="$(readlink "$PATH_LINK" 2>/dev/null || true)"
        if is_managed_path_link "$PATH_LINK"; then
            if [[ -x "$PATH_LINK" ]]; then
                path_state="managed"
                printf '  PATH command:      OK (%s -> %s)\n' "$PATH_LINK" "$ptarget"
            else
                path_state="dangling"
                printf '  PATH command:      dangling (%s -> %s)\n' "$PATH_LINK" "$ptarget"
            fi
        else
            path_state="foreign"
            printf '  PATH command:      foreign symlink (%s -> %s)\n' "$PATH_LINK" "$ptarget"
        fi
    elif [[ -e "$PATH_LINK" ]]; then
        path_state="foreign"
        printf '  PATH command:      foreign file (%s)\n' "$PATH_LINK"
    else
        printf '  PATH command:      absent (%s)\n' "$PATH_LINK"
    fi

    if command -v "$COMMAND_NAME" >/dev/null 2>&1; then
        printf '  command -v %s: %s\n' "$COMMAND_NAME" "$(command -v "$COMMAND_NAME")"
    fi

    if [[ "$user_state" == "foreign" || "$path_state" == "foreign" ]]; then
        overall="conflict"
    elif [[ "$user_state" == "managed" && "$path_state" == "managed" && "$bin_ok" -eq 1 ]]; then
        overall="installed"
    elif [[ "$user_state" == "absent" && "$path_state" == "absent" ]]; then
        overall="not-installed"
    else
        overall="broken"
    fi

    printf '  Overall status:    %s\n' "$overall"
    if [[ "$overall" == "installed" && -x "$PATH_LINK" ]]; then
        local ver_json="" flavor_val="" ver_val="" state_val=""
        ver_json="$("$PATH_LINK" --version --raw-json 2>/dev/null || true)"
        if command -v jq >/dev/null 2>&1 && [[ -n "$ver_json" ]]; then
            ver_val="$(printf '%s' "$ver_json" | jq -r '.version // ""' 2>/dev/null || true)"
            flavor_val="$(printf '%s' "$ver_json" | jq -r '.flavor // ""' 2>/dev/null || true)"
            state_val="$(printf '%s' "$ver_json" | jq -r '.state_dir // ""' 2>/dev/null || true)"
            [[ -n "$ver_val" ]] && printf '  Resolved version:  %s\n' "$ver_val"
            [[ -n "$flavor_val" ]] && printf '  Resolved flavor:   %s\n' "$flavor_val"
            [[ -n "$state_val" ]] && printf '  Resolved state:    %s\n' "$state_val"
        fi
        printf '  Version output:\n'
        ("$PATH_LINK" --version 2>/dev/null || true) | sed 's/^/    /'
    fi
    printf '  Install/update:    make install-debug-cli\n'
    [[ "$overall" == "installed" ]] || return 1
}

case "$ACTION" in
    status) do_status ;;
    install) do_install ;;
    uninstall) do_uninstall ;;
    *)
        printf 'ERROR: Unknown action '\''%s'\''. Expected status, install, or uninstall.\n' "$ACTION" >&2
        exit 2
        ;;
esac
