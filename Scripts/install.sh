#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="dist/Codex Stats.app"
target="$HOME/Applications/Codex Stats.app"
if [[ ! -d "$app" ]]; then Scripts/package.sh; fi
codesign --verify --strict --deep "$app"
mkdir -p "$HOME/Applications"
if [[ -e "$target" ]]; then
    echo "已有同名应用，已保留。新包位于 $PWD/$app" >&2
    exit 2
fi
ditto "$app" "$target"
codesign --verify --strict --deep "$target"
open -g "$target"
