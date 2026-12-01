#!/usr/bin/env bash
# Builds Sweep.app and the `sweep` CLI (release).
#   scripts/build-app.sh            -> build/Sweep.app, build/sweep
#   scripts/build-app.sh --install  -> also copies the app to ~/Applications and the CLI to ~/.local/bin
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
APP_NAME="Sweep"
BUNDLE_ID="dev.local.sweep"
VERSION="1.1.0"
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
</dict>
</plist>
PLIST

# Ad-hoc signature. Note: TCC (Full Disk Access) grants are tied to the signature,
# so an ad-hoc rebuild may need the permission toggled off/on again.
codesign --force --deep --sign - "$APP"
codesign --force --sign - "$OUT/sweep"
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
