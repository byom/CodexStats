#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/dependency.sh
export ZSTD_PREFIX="$PWD/.build/native"
swift build -c release -Xswiftc -DCODEXSTATS_STANDALONE
stage=$(mktemp -d "$PWD/.build/bundle.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Codex Stats.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset" dist
cp .build/release/CodexStats "$app/Contents/MacOS/"
strip -x "$app/Contents/MacOS/CodexStats"
cp Resources/Info.plist "$app/Contents/"
cp Sources/StatsCore/Resources/pricing-v1.json "$app/Contents/Resources/"
cp Resources/Zstd-LICENSE.txt "$app/Contents/Resources/"
cp Docs/使用指南.html "$app/Contents/Resources/UserGuide.html"
swift Scripts/Icon.swift "$stage/AppIcon.iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$stage/AppIcon.iconset"
plutil -lint "$app/Contents/Info.plist"
codesign --force -s - --identifier local.codexstats.desktop --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if otool -L "$app/Contents/MacOS/CodexStats" | tail -n +2 | grep -Eq '(/opt/homebrew|/usr/local|/Users/)'; then
    echo "Unexpected build-machine library dependency" >&2; exit 1
fi
if LC_ALL=C grep -aFq "$PWD" "$app/Contents/MacOS/CodexStats"; then
    echo "Unexpected local build path in packaged application" >&2; exit 1
fi
"$app/Contents/MacOS/CodexStats" --self-test
if [[ -e "dist/Codex Stats.app" ]]; then mv "dist/Codex Stats.app" "$stage/previous.app"; fi
mv "$app" dist/
version=$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)
ditto -c -k --keepParent --norsrc "dist/Codex Stats.app" "dist/Codex-Stats-${version%.0}-macOS-arm64.zip"
echo "Built $PWD/dist/Codex Stats.app"
