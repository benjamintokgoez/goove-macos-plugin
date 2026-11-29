#!/bin/bash
# Build Lumen.app on macOS from the Swift package (no Xcode project needed).
#   ./scripts/build-app.sh            # release build for this Mac, ad-hoc signed
#   ./scripts/build-app.sh universal  # arm64 + x86_64
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHS=()
[ "${1:-}" = "universal" ] && ARCHS=(--arch arm64 --arch x86_64)

# macOS ships bash 3.2, where `set -u` rejects "${ARCHS[@]}" if the array is empty — hence the `+` guard.
swift build -c release --product Lumen ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release --product Lumen ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/Lumen"

APP="build/Lumen.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Lumen"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature: enough to run locally. A stable identity (Developer ID) keeps Full Disk Access /
# Local Network grants across rebuilds; with ad-hoc signing macOS may ask again after each build.
codesign --force --deep --sign "${CODESIGN_IDENTITY:--}" "$APP"
echo "Built $APP  →  open $APP"
