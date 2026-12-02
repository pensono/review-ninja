#!/bin/bash
# Builds "Review Ninja.app" from the Swift package: the release build into
# dist/, or with `bundle.sh debug` the debug build into dist/dev/.
#
# Optional environment variables:
#   MARKETING_VERSION      Overrides CFBundleShortVersionString (e.g. 0.2.0).
#   BUILD_NUMBER           Overrides CFBundleVersion (e.g. 20261202080000).
#   CODESIGN_IDENTITY      Signing identity (defaults to "-" for ad-hoc).
#   CODESIGN_ENTITLEMENTS  Entitlements plist passed to codesign when signing
#                          with a real identity (defaults to Resources/ReviewNinja.entitlements).
#   PROVISIONING_PROFILE   Path to a .provisionprofile embedded in Contents/.
#
# The bundle, its executable, and CFBundleName share one name. While an app
# starts, macOS reports it under its executable's name; a tool that looks the
# running app up by name then finds it from the first moment on.
set -euo pipefail
cd "$(dirname "$0")/.."

config="${1:-release}"
case "$config" in
  release) dir="dist" ;;
  debug) dir="dist/dev" ;;
  *)
    echo "usage: bundle.sh [release|debug]" >&2
    exit 64
    ;;
esac

swift build -c "$config" --product ReviewNinja
build="$(swift build -c "$config" --show-bin-path)"

name="Review Ninja"
app="$dir/$name.app"
staging="$dir/$name.app.new"
rm -rf "$staging"
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"

cp "$build/ReviewNinja" "$staging/Contents/MacOS/$name"
cp Resources/Info.plist "$staging/Contents/Info.plist"
cp Resources/AppIcon.icns "$staging/Contents/Resources/AppIcon.icns"
cp Resources/mermaid.min.js "$staging/Contents/Resources/mermaid.min.js"
cp -R "$build/Highlightr_Highlightr.bundle" "$staging/Contents/Resources/Highlightr_Highlightr.bundle"

if [[ -n "${PROVISIONING_PROFILE:-}" ]]; then
  cp "$PROVISIONING_PROFILE" "$staging/Contents/embedded.provisionprofile"
fi

if [[ -n "${MARKETING_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARKETING_VERSION" "$staging/Contents/Info.plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$staging/Contents/Info.plist"
fi

identity="${CODESIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
  # An ad-hoc signature covering the whole bundle. Without one a downloaded copy
  # is reported as damaged rather than as from an unidentified developer.
  codesign --force --sign - "$staging"
else
  entitlements="${CODESIGN_ENTITLEMENTS:-Resources/ReviewNinja.entitlements}"
  sign_args=(--force --options runtime --timestamp --sign "$identity")
  if [[ -n "$entitlements" ]]; then
    sign_args+=(--entitlements "$entitlements")
  fi
  codesign "${sign_args[@]}" "$staging"
fi

rm -rf "$app"
mv "$staging" "$app"
echo "Built $(pwd)/$app"
