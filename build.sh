#!/bin/bash
# Build DeskWidgets.app (without an Xcode project) into build/.
#   ./build.sh              build only
#   ./build.sh --install    build + copy to $DESKWIDGETS_APP_DIR (default /Applications), restarting the app
# Bundle id: $DESKWIDGETS_BUNDLE_ID, else the id of an already-installed DeskWidgets.app (keeps its
# permissions + settings), else io.github.deskwidgets.DeskWidgets.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/DeskWidgets.app
DEST_DIR="${DESKWIDGETS_APP_DIR:-/Applications}"
DEFAULT_ID="io.github.deskwidgets.DeskWidgets"
BUNDLE_ID="${DESKWIDGETS_BUNDLE_ID:-}"
if [[ -z "$BUNDLE_ID" ]]; then
  for p in "$DEST_DIR/DeskWidgets.app" /Applications/DeskWidgets.app "$HOME/Applications/DeskWidgets.app"; do
    if [[ -f "$p/Contents/Info.plist" ]]; then
      BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$p/Contents/Info.plist" 2>/dev/null || true)"
      [[ -n "$BUNDLE_ID" ]] && break
    fi
  done
fi
BUNDLE_ID="${BUNDLE_ID:-$DEFAULT_ID}"
ARCH="$(uname -m)"; [[ "$ARCH" == "arm64" || "$ARCH" == "x86_64" ]] || ARCH=arm64

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -O -swift-version 5 -target "$ARCH-apple-macosx14.0" \
  -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
  -o "$APP/Contents/MacOS/DeskWidgets" Sources/*.swift
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --verbose "$APP"
echo "Build OK: $APP ($BUNDLE_ID, $ARCH)"
if [[ "${1:-}" == "--install" ]]; then
  # Quit only the copy that is being replaced.
  for pid in $(pgrep -x DeskWidgets 2>/dev/null || true); do
    exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    if [[ "$exe" == "$DEST_DIR/DeskWidgets.app/"* ]]; then kill "$pid" 2>/dev/null || true; sleep 1; fi
  done
  mkdir -p "$DEST_DIR"
  rm -rf "$DEST_DIR/DeskWidgets.app"
  cp -R "$APP" "$DEST_DIR/DeskWidgets.app"
  echo "Installed: $DEST_DIR/DeskWidgets.app"
fi
