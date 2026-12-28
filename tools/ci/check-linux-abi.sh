#!/usr/bin/env bash
# Keep Linux archives loadable on Ubuntu 22.04 (glibc 2.35), on both architectures.
set -euo pipefail
export LC_ALL=C

bin="${1:?usage: check-linux-abi.sh <binary>}"
limit=GLIBC_2.35
elf="$(readelf --wide --dynamic --version-info "$bin")"
if [[ "$elf" == *'(RELR)'* || "$elf" == *GLIBC_ABI_DT_RELR* ]]; then
    echo "$bin: DT_RELR requires a newer loader; build with BLOOD_NO_RELR=1" >&2
    exit 1
fi

# Disabling packed relocations alone does not constrain libc symbol versions.
required="$(awk '/Name: GLIBC_[0-9]/ {print $3}' <<< "$elf" | sort -V | tail -n 1)"
if [[ -z "$required" ]] || ! printf '%s\n' "$required" "$limit" | sort -VC; then
    echo "$bin: expected glibc requirements <= $limit, got ${required:-none}" >&2
    exit 1
fi
echo "$bin: no DT_RELR; highest required glibc version: $required"
