#!/bin/bash
# Runs the package's tests.
#
# Swift Testing ships with the Command Line Tools but is not on the default
# search paths there, so without full Xcode the paths have to be given by hand.
set -euo pipefail
cd "$(dirname "$0")/.."

developer_dir="$(xcode-select -p)"
cmd=(swift test)
if [[ "$developer_dir" == *CommandLineTools* ]]; then
  frameworks="$developer_dir/Library/Developer/Frameworks"
  libraries="$developer_dir/Library/Developer/usr/lib"
  cmd+=(
    -Xswiftc -F -Xswiftc "$frameworks"
    -Xlinker -F -Xlinker "$frameworks"
    -Xlinker -rpath -Xlinker "$frameworks"
    -Xlinker -rpath -Xlinker "$libraries"
    -Xswiftc -plugin-path -Xswiftc "$developer_dir/usr/lib/swift/host/plugins/testing"
  )
fi
cmd+=("$@")

if [[ "${CI:-}" != "true" ]]; then
  exec "${cmd[@]}"
fi

# On CI, wrap in a PTY so Swift Testing flushes every line immediately, and
# enforce a watchdog timeout that samples any hung test runner instead of
# burning runner minutes until the job timeout.
timeout_secs="${MAC_TEST_TIMEOUT:-120}"

# Build tests first (outside the execution watchdog).
build_cmd=(swift build --build-tests)
if [[ "$developer_dir" == *CommandLineTools* ]]; then
  build_cmd+=(
    -Xswiftc -F -Xswiftc "$frameworks"
    -Xlinker -F -Xlinker "$frameworks"
    -Xlinker -rpath -Xlinker "$frameworks"
    -Xlinker -rpath -Xlinker "$libraries"
    -Xswiftc -plugin-path -Xswiftc "$developer_dir/usr/lib/swift/host/plugins/testing"
  )
fi
"${build_cmd[@]}"

run_cmd=("${cmd[@]}" --skip-build)
script -q /dev/null "${run_cmd[@]}" </dev/null &
test_pid=$!

(
  sleep "$timeout_secs"
  if kill -0 "$test_pid" 2>/dev/null; then
    echo "" >&2
    echo "::error::Mac tests timed out after ${timeout_secs}s — sampling active test processes..." >&2
    ps -axo pid,ppid,stat,time,command | grep -E "swift|ReviewNinja|git|rg" | grep -v grep >&2 || true
    for helper_pid in $(pgrep -f "swiftpm-testing|ReviewNinjaPackageTests" || true); do
      echo "=== sample pid $helper_pid ===" >&2
      sample "$helper_pid" 1 2>&1 | head -n 200 >&2 || true
    done
    pkill -TERM -P "$test_pid" 2>/dev/null || true
    kill -TERM "$test_pid" 2>/dev/null || true
    sleep 2
    pkill -KILL -P "$test_pid" 2>/dev/null || true
    kill -KILL "$test_pid" 2>/dev/null || true
  fi
) &
watchdog_pid=$!

set +e
wait "$test_pid"
status=$?
set -e
kill "$watchdog_pid" 2>/dev/null || true
wait "$watchdog_pid" 2>/dev/null || true
exit "$status"
