#!/bin/bash
# Rebuild the pinned static library at the same deployment target as the app.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.build/native"
mkdir -p "$root"
if [ -f "$root/lib/libzstd.a" ] && [ -f "$root/include/zstd_errors.h" ]; then exit 0; fi
if [ ! -f "$root/zstd.tar.gz" ]; then
    curl --fail --silent --show-error --location --max-time 90 --retry 2 \
      https://codeload.github.com/facebook/zstd/tar.gz/refs/tags/v1.5.7 -o "$root/zstd.tar.gz"
fi
echo "37d7284556b20954e56e1ca85b80226768902e2edabd3b649e9e72c0c9012ee3  $root/zstd.tar.gz" | shasum -a 256 -c -
# Upstream Makefiles split absolute paths on whitespace. Keep their work
# directory private and free of spaces even if the checkout is in "My Projects".
work=$(mktemp -d /tmp/codexstats-zstd.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
base="$work/zstd-1.5.7"
tar -xzf "$root/zstd.tar.gz" -C "$work"
MACOSX_DEPLOYMENT_TARGET=14.0 make -s -j4 -C "$base/lib" ZSTD_LEGACY_SUPPORT=0 ZSTD_LIB_DICTBUILDER=0 ZSTD_LIB_DEPRECATED=0 libzstd.a
mkdir -p "$root/lib" "$root/include"
cp "$base/lib/zstd.h" "$base/lib/zstd_errors.h" "$root/include/"
cp "$base/lib/libzstd.a" "$root/lib/"
