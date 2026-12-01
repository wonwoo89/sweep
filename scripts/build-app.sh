#!/usr/bin/env bash
# Builds Sweep.app and the `sweep` CLI (release).
#   scripts/build-app.sh            -> build/Sweep.app, build/sweep
#   scripts/build-app.sh --install  -> also copies the app to ~/Applications and the CLI to ~/.local/bin
# Signs with the "Sweep Local Signing" certificate when it is in the keychain (scripts/setup-signing.sh),
# otherwise ad-hoc. SWEEP_REQUIRE_SIGNING=1 makes a missing certificate an error.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
APP_NAME="Sweep"
BUNDLE_ID="dev.local.sweep"
VERSION="0.1.2"
UPDATE_REPO="wonwoo89/sweep"
CERT_NAME="Sweep Local Signing"
PUBKEY_FILE="$ROOT/Resources/update-public-key.txt"
OUT="$ROOT/build"
APP="$OUT/$APP_NAME.app"

# Apple Silicon only (the team has no Intel Macs).
ARCHS=(--arch arm64)
swift build -c release "${ARCHS[@]}" --product SweepApp
swift build -c release "${ARCHS[@]}" --product sweep
BIN_DIR="$(swift build -c release "${ARCHS[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SweepApp" "$APP/Contents/MacOS/Sweep"
cp "$BIN_DIR/sweep" "$OUT/sweep"

ICNS="$ROOT/Resources/AppIcon.icns"
if [[ ! -f "$ICNS" ]]; then
  TMP=$(mktemp -d)
  swift scripts/make-icon.swift "$TMP/icon.png"
  SET="$TMP/AppIcon.iconset"
  mkdir -p "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$TMP/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$ICNS"
  rm -rf "$TMP"
fi
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"

# Auto-update is enabled only when the release public key is present.
UPDATE_KEYS=""
if [[ -f "$PUBKEY_FILE" ]]; then
  UPDATE_KEYS="<key>SweepUpdateRepo</key><string>$UPDATE_REPO</string>
  <key>SweepUpdatePublicKey</key><string>$(tr -d '[:space:]' < "$PUBKEY_FILE")</string>"
elif [[ "${SWEEP_REQUIRE_SIGNING:-}" == 1 ]]; then
  echo "error: $PUBKEY_FILE missing (run scripts/setup-signing.sh)" >&2
  exit 1
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Sweep</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>ko</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppleEventsUsageDescription</key><string>App Store로 설치한 앱처럼 직접 옮길 수 없는 앱을 Finder를 통해 휴지통으로 옮깁니다.</string>
  $UPDATE_KEYS
</dict>
</plist>
PLIST

# TCC (Full Disk Access) grants follow the designated requirement. With the certificate it is
# "identifier + certificate hash" and stays the same across builds; ad-hoc uses the cdhash, which changes.
# The certificate is self-signed and untrusted, so it is selected by SHA-1 (codesign rejects it by name).
SIGN_ID=$(security find-identity -p codesigning 2>/dev/null | awk -v n="\"$CERT_NAME\"" 'index($0, n) { print $2; exit }')
if [[ -n "$SIGN_ID" ]]; then
  echo "signing with: $CERT_NAME ($SIGN_ID)"
elif [[ "${SWEEP_REQUIRE_SIGNING:-}" == 1 ]]; then
  echo "error: '$CERT_NAME' certificate not found (run scripts/setup-signing.sh)" >&2
  exit 1
else
  SIGN_ID="-"
  echo "warning: '$CERT_NAME' not found, signing ad-hoc (Full Disk Access resets on every build)" >&2
fi
codesign --force --sign "$SIGN_ID" "$APP"
codesign --force --sign "$SIGN_ID" --identifier "$BUNDLE_ID.cli" "$OUT/sweep"
echo "built: $APP"
echo "built: $OUT/sweep"

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications/$APP_NAME.app"
  mkdir -p "$HOME/Applications" "$HOME/.local/bin"
  osascript -e "quit app id \"$BUNDLE_ID\"" 2>/dev/null || true
  sleep 1
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  cp "$OUT/sweep" "$HOME/.local/bin/sweep"
  echo "installed: $DEST"
  echo "installed: $HOME/.local/bin/sweep"
  open "$DEST"
fi
