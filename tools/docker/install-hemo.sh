#!/bin/sh
# Install the pinned Hemoglobin browser (GPL-3.0, a separate program that surf runs) into /usr/local.
# usage: tools/docker/install-hemo.sh   (needs curl, tar and root)
set -eu
VERSION=0.8.0
case "$(uname -m)" in
    x86_64) arch=x86_64 sha=b0d5c95885b667f18589dfeb4d75ecfc8d225bd801bb9ba162b978ea216c605b ;;
    aarch64 | arm64) arch=aarch64 sha=d658f9e22db91c39b941cd8ebad8043f75aaf4b29ecc93d0c252ab0ce477c9f6 ;;
    *) echo "install-hemo: unsupported machine $(uname -m)" >&2; exit 1 ;;
esac
src="https://github.com/G-man3207/Hemoglobin"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp/hemo.tar.gz" "$src/releases/download/v$VERSION/hemoglobin-linux-$arch.tar.gz"
echo "$sha  $tmp/hemo.tar.gz" | sha256sum -c - >/dev/null
tar -xzf "$tmp/hemo.tar.gz" -C "$tmp"
install -m 0755 "$tmp/bin/hemo" /usr/local/bin/hemo
mkdir -p /usr/share/doc/hemoglobin
cp "$tmp"/share/doc/hemoglobin/* /usr/share/doc/hemoglobin/
echo "Hemoglobin $VERSION, GPL-3.0. Source: $src/tree/v$VERSION" >/usr/share/doc/hemoglobin/SOURCE
hemo --version
