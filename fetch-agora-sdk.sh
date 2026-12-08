#!/bin/bash
# Download the Agora SDKs (macOS slices only) into vendor/agora/, then run ./build.sh: Signaling (the phone relay)
# and RTC (the PM voice of "Ngobrol"). Without them the app builds and runs as before; only those two features are
# unavailable.
#
# Source: the binary targets of Agora's official Swift packages, https://github.com/AgoraIO/AgoraRtm_Apple (tag 2.3.1)
# and https://github.com/AgoraIO/AgoraRtcEngine_macOS (tag 4.6.4, audio core only); the checksums below are the ones
# in their Package.swift. Both use aosl 1.3.5 (same binary). The SDKs are Agora's proprietary code, used under the
# Agora Terms of Service: they are not part of this repository (vendor/ is ignored by git) and must not be
# redistributed on their own.
set -euo pipefail
cd "$(dirname "$0")"
DEST="${DESKWIDGETS_AGORA_SDK:-vendor/agora}"
BASE="https://download.agora.io/rtm2/release"
RTC="https://download.agora.io/swiftpm/AgoraRtcEngine_macOS/4.6.4"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch() {  # name url sha256
  local zip="$TMP/$1.zip"
  echo "Downloading $1"
  curl -sSfL -o "$zip" "$2"
  echo "$3  $zip" | shasum -a 256 -c - >/dev/null || { echo "checksum mismatch: $1" >&2; exit 1; }
  mkdir -p "$TMP/x"
  unzip -q "$zip" "$1.xcframework/macos-arm64_x86_64/*" -d "$TMP/x"
}
fetch AgoraRtmKit "$BASE/AgoraRtmKit.xcframework_2.3.1.zip" 8b40e9352776f07a8184f1a23b85c2a160f74d85a7c5230b992f6e0ad3826fe1
fetch aosl "$BASE/aosl.xcframework_1.3.5.zip" 74c15ef78794e3e97fbde705780e97a75f6ed184533f3d79fdf8091c1b62186b
fetch AgoraRtcKit "$RTC/AgoraRtcKit.xcframework.zip" a421042080a9643eacf1befa6ed8f87a3207c175486118efdc0878773254b662
fetch Agorafdkaac "$RTC/Agorafdkaac.xcframework.zip" 5b1f0209bc60335560ebb5ebe10c5276d48637c3f4b5e7b7273c565f5b9b6ebd
fetch Agoraffmpeg "$RTC/Agoraffmpeg.xcframework.zip" c66d62a6ce6c0512a2f6fa66d17c38433a604d875d3a06c1744398ed8ae2437b
fetch AgoraSoundTouch "$RTC/AgoraSoundTouch.xcframework.zip" 502ff54c8e9d0cf49385ae8504b468273ab5c17c0fcd6978d5270764a7c522cf
fetch video_dec "$RTC/video_dec.xcframework.zip" 9cffb0a110178f5d10ffdb74ddf87317c8b369d4d4e70acf890f8db03186e852
mkdir -p "$DEST"
for f in "$TMP"/x/*.xcframework; do
  rm -rf "$DEST/$(basename "$f")"
  mv "$f" "$DEST/"
done
echo "OK: $DEST (now run ./build.sh)"
