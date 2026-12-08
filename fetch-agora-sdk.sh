#!/bin/bash
# Download the Agora Signaling SDK (macOS slices only) for the relay into vendor/agora/, then run ./build.sh.
# Without it the app builds and runs as before; only the relay is unavailable.
#
# Source: the binary targets of Agora's official Swift package, https://github.com/AgoraIO/AgoraRtm_Apple (tag 2.3.1);
# the checksums below are the ones in its Package.swift. The SDK is Agora's proprietary code, used under the Agora
# Terms of Service: it is not part of this repository (vendor/ is ignored by git) and must not be redistributed on
# its own.
set -euo pipefail
cd "$(dirname "$0")"
DEST="${DESKWIDGETS_AGORA_SDK:-vendor/agora}"
BASE="https://download.agora.io/rtm2/release"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch() {  # name version sha256
  local zip="$1.xcframework_$2.zip"
  echo "Downloading $zip"
  curl -sSfL -o "$TMP/$zip" "$BASE/$zip"
  echo "$3  $TMP/$zip" | shasum -a 256 -c - >/dev/null || { echo "checksum mismatch: $zip" >&2; exit 1; }
  mkdir -p "$TMP/x"
  unzip -q "$TMP/$zip" "$1.xcframework/macos-arm64_x86_64/*" -d "$TMP/x"
}
fetch AgoraRtmKit 2.3.1 8b40e9352776f07a8184f1a23b85c2a160f74d85a7c5230b992f6e0ad3826fe1
fetch aosl 1.3.5 74c15ef78794e3e97fbde705780e97a75f6ed184533f3d79fdf8091c1b62186b
rm -rf "$DEST/AgoraRtmKit.xcframework" "$DEST/aosl.xcframework"
mkdir -p "$DEST"
mv "$TMP/x/AgoraRtmKit.xcframework" "$TMP/x/aosl.xcframework" "$DEST/"
echo "OK: $DEST (now run ./build.sh)"
