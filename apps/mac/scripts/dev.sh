#!/bin/bash
# Runs a debug build of the app in the foreground: its log prints here, and
# Ctrl-C quits it. Arguments are passed on to the app.
#
# The build runs from an app bundle rather than through `swift run`, so it has
# the app's bundle id, and with it the preferences and sign-in of the release
# build.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" == "--watch" || "${1:-}" == "-w" ]]; then
  shift
  exec node ./scripts/dev-watch.mjs "$@"
fi

./scripts/bundle.sh debug
# Copies the app's unified log messages (info and above) to stderr, unredacted.
export OS_ACTIVITY_DT_MODE=YES
exec "dist/dev/Review Ninja.app/Contents/MacOS/Review Ninja" "$@"
