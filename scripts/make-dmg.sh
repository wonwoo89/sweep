#!/usr/bin/env bash
# Builds Sweep.app + CLI and packages them into build/Sweep-<version>.dmg for sharing.
# The app is ad-hoc signed (no Developer ID), so recipients must clear quarantine once (see 설치 방법.txt).
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
OUT="$ROOT/build"

scripts/build-app.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$OUT/Sweep.app/Contents/Info.plist")
DMG="$OUT/Sweep-$VERSION.dmg"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$OUT/Sweep.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir -p "$STAGE/CLI"
cp "$OUT/sweep" "$STAGE/CLI/sweep"

cat > "$STAGE/설치 방법.txt" <<'TXT'
Sweep — macOS 정리 도구 (사내 공유용, Apple 공증 없음)

[앱 설치]
1. Sweep.app 을 Applications 폴더로 끌어다 놓습니다.
2. 터미널에서 한 번 실행합니다 (인터넷에서 받은 파일 표시 제거):
     xattr -dr com.apple.quarantine /Applications/Sweep.app
   또는: 앱을 열어 경고가 뜨면 시스템 설정 > 개인정보 보호 및 보안 > 하단 "그래도 열기"
3. (권장) 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한에 Sweep 추가
   → 휴지통·메일 첨부까지 스캔됩니다. 권한을 준 뒤 앱을 다시 실행하세요.

[CLI 설치 (선택)]
  mkdir -p ~/.local/bin
  cp /Volumes/Sweep/CLI/sweep ~/.local/bin/
  xattr -d com.apple.quarantine ~/.local/bin/sweep 2>/dev/null
  sweep doctor        # 권한·도구 점검
  sweep scan -d       # 스캔만 (아무것도 지우지 않음)

[주의]
- 캐시·로그·빌드 산출물(node_modules 등)은 영구 삭제됩니다. 정리 전에 목록을 확인하세요.
  휴지통을 거치게 하려면 앱 설정(⌘,) > "영구 삭제 대신 휴지통으로 이동".
- 앱 제거·대용량 파일은 휴지통으로 이동되어 복구할 수 있습니다.
- 홈 폴더 밖, Documents 등 최상위 폴더, 키체인·iCloud·.ssh 는 지울 수 없게 막혀 있습니다.
TXT

rm -f "$DMG"
hdiutil create -volname "Sweep" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG" >/dev/null
codesign --force --sign - "$DMG"
echo "dmg: $DMG ($(du -h "$DMG" | cut -f1))"
