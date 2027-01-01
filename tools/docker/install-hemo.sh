#!/bin/sh
# Install the pinned Hemoglobin browser (GPL-3.0, a separate program that surf runs) into /usr/local.
# usage: tools/docker/install-hemo.sh   (needs curl, tar and root)
set -eu
VERSION=0.8.1
case "$(uname -m)" in
    x86_64) arch=x86_64 sha=50c7aca4bc1a1280722bfb4ef68b25077b85c471e8af4d512ef7f1a7ff8b4cc7 ;;
    aarch64 | arm64) arch=aarch64 sha=508d4e7b5f2d0134e6d393c44a6cda249fb78fce30ca4260c1d45f4df6c6ef74 ;;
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
