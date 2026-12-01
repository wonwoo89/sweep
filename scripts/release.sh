#!/usr/bin/env bash
# Publishes a signed release to GitHub.
#   1. Set VERSION in scripts/build-app.sh and commit.
#   2. scripts/release.sh NOTES.md
# Builds the DMG with the certificate and update key (both required), tags v<VERSION> on HEAD if needed,
# pushes, and creates the GitHub release with Sweep-<VERSION>.dmg and its .sig.
# gh must be logged in to the repo owner's account (with several accounts: GH_TOKEN=$(gh auth token -u <user>)).
set -euo pipefail

cd "$(dirname "$0")/.."
NOTES="${1:?usage: scripts/release.sh NOTES.md}"
[[ -f "$NOTES" ]] || { echo "error: $NOTES not found" >&2; exit 1; }
NOTES=$(cd "$(dirname "$NOTES")" && pwd)/$(basename "$NOTES")

VERSION=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' scripts/build-app.sh)
REPO=$(sed -n 's/^UPDATE_REPO="\(.*\)"$/\1/p' scripts/build-app.sh)
TAG="v$VERSION"

[[ -z "$(git status --porcelain)" ]] || { echo "error: working tree is not clean" >&2; exit 1; }
[[ "$(git branch --show-current)" == main ]] || { echo "error: release from main" >&2; exit 1; }
[[ -f Resources/update-public-key.txt ]] || { echo "error: run scripts/setup-signing.sh and commit Resources/update-public-key.txt" >&2; exit 1; }
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "error: release $TAG already exists" >&2; exit 1
fi
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  [[ "$(git rev-parse "$TAG^{commit}")" == "$(git rev-parse HEAD)" ]] \
    || { echo "error: tag $TAG exists on another commit" >&2; exit 1; }
else
  git tag -a "$TAG" -m "$TAG"
fi

SWEEP_REQUIRE_SIGNING=1 scripts/make-dmg.sh
DMG="build/Sweep-$VERSION.dmg"
SIGINFO=$(codesign -dvv build/Sweep.app 2>&1)
grep -q "Authority=Sweep Local Signing" <<<"$SIGINFO" \
  || { echo "error: app is not signed with the Sweep certificate" >&2; exit 1; }

git push origin main "$TAG"
gh release create "$TAG" "$DMG" "$DMG.sig" --repo "$REPO" --verify-tag \
  --title "Sweep $VERSION" --notes-file "$NOTES"
cp "$DMG" "$HOME/Desktop/"
echo "released: https://github.com/$REPO/releases/tag/$TAG"
echo "copied:   $HOME/Desktop/$(basename "$DMG")"
