#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-run}"
APP_NAME=WudCompress
BUILD_DIR="${WUD_BUILD_DIR:-$PWD/.build}"
APP="$BUILD_DIR/Build/Products/Release/$APP_NAME.app"
pkill -f "^$APP/Contents/MacOS/$APP_NAME([[:space:]]|$)" >/dev/null 2>&1 || true
xcodebuild -quiet -project WudCompress.xcodeproj -scheme WudCompress -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$BUILD_DIR" build
case "$MODE" in
  run) /usr/bin/open -n "$APP" ;;
  --debug|debug) lldb -- "$APP/Contents/MacOS/$APP_NAME" ;;
  --logs|logs) /usr/bin/open -n "$APP"
    /usr/bin/log stream --info --style compact --predicate 'process == "WudCompress"' ;;
  --telemetry|telemetry) /usr/bin/open -n "$APP"
    /usr/bin/log stream --info --style compact --predicate 'subsystem == "local.wudcompress.mac"' ;;
  --verify|verify) /usr/bin/open -n "$APP"
    sleep 1
    pgrep -x "$APP_NAME" >/dev/null ;;
  *) echo "usage: $0 [run|--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
