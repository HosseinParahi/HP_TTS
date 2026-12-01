#!/bin/bash
# Build ReadAloud.app (and a .dmg) from the Swift package.
#   macos/scripts/build-app.sh [--no-dmg]
# Output: macos/dist/ReadAloud.app, macos/dist/ReadAloud-<version>-macos-arm64.dmg
# Signs with the first "Apple Development"/"Developer ID Application" identity in the keychain,
# or ad-hoc if there is none (then macOS asks for Accessibility again after every rebuild).
set -euo pipefail
MAC=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$MAC/.." && pwd)
VERSION=1.0.0
APP=$MAC/dist/ReadAloud.app

[[ -f $MAC/vendor/lib/libonnxruntime.1.dylib && -f $ROOT/models/kokoro-v1.0.int8.onnx ]] || "$MAC/scripts/fetch-deps.sh"

cd "$MAC"
swift build -c release --product ReadAloud
BIN=$(swift build -c release --show-bin-path)/ReadAloud

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources/models"
cp "$BIN" "$APP/Contents/MacOS/ReadAloud"
cp "$MAC/vendor/lib/libonnxruntime.1.dylib" "$MAC/vendor/lib/libespeak-ng.1.dylib" "$APP/Contents/Frameworks/"
# The dev rpath points into vendor/; the bundle only needs @executable_path/../Frameworks.
install_name_tool -delete_rpath "$MAC/vendor/lib" "$APP/Contents/MacOS/ReadAloud" 2>/dev/null || true

M=$APP/Contents/Resources/models
cp "$ROOT/models/kokoro-v1.0.int8.onnx" "$ROOT/models/voices-v1.0.bin" \
   "$ROOT/models/en_US-lessac-medium.onnx" "$ROOT/models/en_US-lessac-medium.onnx.json" "$M/"
cp "$ROOT/shared/kokoro/kokoro_vocab.json" "$M/"
mkdir -p "$M/espeak-ng"
cp -R "$ROOT/models/espeak-ng/espeak-ng-data" "$M/espeak-ng/"
cp "$MAC/Resources/AppIcon.icns" "$APP/Contents/Resources/" 2>/dev/null || true

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ReadAloud</string>
  <key>CFBundleDisplayName</key><string>ReadAloud</string>
  <key>CFBundleIdentifier</key><string>com.hosseinparahi.readaloud</string>
  <key>CFBundleExecutable</key><string>ReadAloud</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>Kokoro-82M (Apache-2.0), Piper (MIT), espeak-ng (GPL-3.0), ONNX Runtime (MIT)</string>
</dict>
</plist>
EOF

# Signing, in order of preference:
#  1. an Apple Development / Developer ID identity in the login keychain (works from a local Terminal);
#  2. the local self-signed "ReadAloud Local Dev" identity from scripts/make-dev-cert.sh, kept in its own
#     keychain file. Over SSH the login keychain is locked (errSecInternalComponent), and this keeps the
#     signature stable across rebuilds, so the Accessibility permission survives them;
#  3. ad-hoc (macOS then asks for Accessibility again after every rebuild).
DEVKC=$HOME/.readaloud-signing/dev.keychain-db
KC_ARGS=()
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -E '"(Developer ID Application|Apple Development):' | head -1 | sed -E 's/.*"(.*)"/\1/' || true)
sign() { codesign --force --timestamp=none ${KC_ARGS[@]+"${KC_ARGS[@]}"} --sign "${IDENTITY:--}" "$@"; }
sign_all() { for lib in "$APP"/Contents/Frameworks/*.dylib; do sign "$lib" || return 1; done; sign "$APP"; }
if [[ -z $IDENTITY ]] || ! sign_all 2>/tmp/readaloud-codesign.log; then
  [[ -n $IDENTITY ]] && echo "signing with '$IDENTITY' failed: $(tail -1 /tmp/readaloud-codesign.log)" >&2
  IDENTITY=
  if [[ -f $DEVKC ]] && security unlock-keychain -p readaloud "$DEVKC" 2>/dev/null; then
    IDENTITY="ReadAloud Local Dev"; KC_ARGS=(--keychain "$DEVKC")
    sign_all 2>/tmp/readaloud-codesign.log || { echo "local dev signing failed: $(tail -1 /tmp/readaloud-codesign.log)" >&2; IDENTITY=; KC_ARGS=(); }
  fi
  [[ -z $IDENTITY ]] && { echo "signing ad-hoc (run scripts/make-dev-cert.sh for a stable signature)" >&2; sign_all; }
fi
codesign --verify --deep --strict "$APP"
echo "built $APP ($(du -sh "$APP" | cut -f1), signed: ${IDENTITY:-ad-hoc})"

if [[ ${1:-} != --no-dmg ]]; then
  DMG=$MAC/dist/ReadAloud-$VERSION-macos-arm64.dmg
  STAGE=$(mktemp -d)
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  hdiutil create -quiet -volname ReadAloud -srcfolder "$STAGE" -format UDZO "$DMG"
  rm -rf "$STAGE"
  echo "built $DMG ($(du -h "$DMG" | cut -f1))"
fi
