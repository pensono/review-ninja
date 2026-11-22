#!/bin/bash
# Runs a debug build of the app in the foreground: its log prints here, and
# Ctrl-C quits it. Arguments are passed on to the app.
#
# The build runs from an app bundle rather than through `swift run`, so it has
# the app's bundle id, and with it the preferences and sign-in of the release
# build.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/bundle.sh debug
exec "dist/dev/Review Ninja.app/Contents/MacOS/Review Ninja" "$@"
