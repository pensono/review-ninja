#!/bin/bash
# Packages dist/"Review Ninja.app" into a signed installer package for the
# Mac App Store at dist/Review-Ninja.pkg (or the path passed as the first argument).
# Requires INSTALLER_IDENTITY (e.g. "3rd Party Mac Developer Installer: ...").
set -euo pipefail
cd "$(dirname "$0")/.."

app="dist/Review Ninja.app"
out="${1:-dist/Review-Ninja.pkg}"

if [[ ! -d "$app" ]]; then
  echo "missing $app — run ./scripts/bundle.sh first" >&2
  exit 1
fi

if [[ -z "${INSTALLER_IDENTITY:-}" ]]; then
  echo "missing INSTALLER_IDENTITY (e.g. '3rd Party Mac Developer Installer: Your Name (TEAMID)')" >&2
  exit 1
fi

rm -f "$out"
productbuild \
  --component "$app" /Applications \
  --sign "$INSTALLER_IDENTITY" \
  "$out"

echo "Built $(pwd)/$out"
