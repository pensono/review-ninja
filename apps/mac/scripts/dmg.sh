#!/bin/bash
# Packages dist/"Review Ninja.app" into a drag-to-Applications disk image at
# dist/Review-Ninja.dmg (or the path passed as the first argument).
# Set CODESIGN_IDENTITY (other than "-") to also code-sign the resulting DMG.
set -euo pipefail
cd "$(dirname "$0")/.."

app="dist/Review Ninja.app"
out="${1:-dist/Review-Ninja.dmg}"

if [[ ! -d "$app" ]]; then
  echo "missing $app — run ./scripts/bundle.sh first" >&2
  exit 1
fi

staging="$(mktemp -d "${TMPDIR:-/tmp}/review-ninja-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

cp -R "$app" "$staging/Review Ninja.app"
ln -s /Applications "$staging/Applications"

rm -f "$out"
hdiutil create \
  -volname "Review Ninja" \
  -srcfolder "$staging" \
  -ov \
  -format UDZO \
  "$out"

if [[ -n "${CODESIGN_IDENTITY:-}" && "${CODESIGN_IDENTITY}" != "-" ]]; then
  codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$out"
fi

echo "Built $(pwd)/$out"
