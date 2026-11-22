#!/bin/bash
# Builds "Review Ninja.app" from the Swift package: the release build into
# dist/, or with `bundle.sh debug` the debug build into dist/dev/.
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
# SwiftPM's generated resource lookup expects a package's resource bundle at the
# top of the app, beside Contents, so the syntax themes go there.
cp -R "$build/Highlightr_Highlightr.bundle" "$staging/Highlightr_Highlightr.bundle"

rm -rf "$app"
mv "$staging" "$app"
echo "Built $(pwd)/$app"
