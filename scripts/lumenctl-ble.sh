#!/bin/bash
# Run `lumenctl ble …` on macOS with a Bluetooth permission of its own.
#   ./scripts/lumenctl-ble.sh scan
#   ./scripts/lumenctl-ble.sh probe <id>
#   ./scripts/lumenctl-ble.sh set <id> --on --brightness 40 --kelvin 3000 --profile segmented
#
# Why: macOS kills a process that touches Bluetooth unless the app responsible for it declares
# NSBluetoothAlwaysUsageDescription. A bare `swift run` binary borrows that identity from whatever
# started it, which may not declare it. So: wrap lumenctl in a minimal .app and start it with `open`,
# which makes it responsible for itself. (`open` does not forward the exit code: read the output.)
set -euo pipefail
cd "$(dirname "$0")/.."

swift build --product lumenctl
BIN="$(swift build --product lumenctl --show-bin-path)/lumenctl"

APP="build/lumenctl-ble.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/lumenctl"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleExecutable -string lumenctl "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.lumen.lumenctl "$APP/Contents/Info.plist"
plutil -replace CFBundleName -string lumenctl-ble "$APP/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string lumenctl-ble "$APP/Contents/Info.plist"
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$APP"

OUT="$(mktemp -t lumenctl-ble)"
ERR="$(mktemp -t lumenctl-ble)"
tail -f "$OUT" &
TAIL=$!
# `wait` reaps tail quietly; without it bash prints "Terminated: 15".
trap 'kill "$TAIL" 2>/dev/null; wait "$TAIL" 2>/dev/null; rm -f "$OUT" "$ERR"' EXIT

open -n -W --stdout "$OUT" --stderr "$ERR" "$APP" --args ble "$@"
sleep 1   # let tail print the last lines
cat "$ERR" >&2
