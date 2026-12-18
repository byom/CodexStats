#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -d /Applications/Xcode.app/Contents/Developer && -z "${DEVELOPER_DIR:-}" ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
export ZSTD_PREFIX="$PWD/.build/native"
Scripts/dependency.sh
mkdir -p .build/check
xcrun swift test --scratch-path .build/tests "$@"
