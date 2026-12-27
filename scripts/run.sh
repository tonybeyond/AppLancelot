#!/bin/bash
# Tests, builds (Release) and installs AppLancelot in ~/Applications, then opens it.
# Built outside iCloud Drive: its extended attributes break code signing.
#   scripts/run.sh [--benchmark]
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$HOME/Library/Caches/AppLancelot"
APP="$HOME/Applications/AppLancelot.app"
swift test --quiet --package-path Packages/LauncherKit --scratch-path "$WORK/spm"
xcodegen generate --quiet
xcodebuild build -quiet -project AppLancelot.xcodeproj -scheme AppLancelot -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$WORK/dd"
pkill -x AppLancelot || true
rm -rf "$APP"
ditto "$WORK/dd/Build/Products/Release/AppLancelot.app" "$APP"
codesign --verify --strict "$APP"
if [ "${1:-}" = "--benchmark" ]; then "$APP/Contents/MacOS/AppLancelot" --benchmark; fi
open "$APP"
