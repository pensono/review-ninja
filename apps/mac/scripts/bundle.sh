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

tmp_files=()
cleanup() {
  if (( ${#tmp_files[@]} > 0 )); then
    rm -rf "${tmp_files[@]}"
  fi
}
trap cleanup EXIT

identity="${CODESIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
  # An ad-hoc signature covering the whole bundle. Without one a downloaded copy
  # is reported as damaged rather than as from an unidentified developer.
  codesign --force --sign - "$staging"
else
  entitlements="${CODESIGN_ENTITLEMENTS:-Resources/ReviewNinja.entitlements}"
  profile_plist=""

  if [[ -n "${PROVISIONING_PROFILE:-}" ]]; then
    profile_plist="$(mktemp "${TMPDIR:-/tmp}/review-ninja-profile.XXXXXX.plist")"
    tmp_files+=("$profile_plist")
    security cms -D -i "$PROVISIONING_PROFILE" > "$profile_plist"

    # Merge application-identifier & team-identifier from the provisioning profile
    # into the signed entitlements (required for TestFlight; avoids ITMS-90886).
    merged_entitlements="$(mktemp "${TMPDIR:-/tmp}/review-ninja-entitlements.XXXXXX.plist")"
    tmp_files+=("$merged_entitlements")
    if [[ -n "$entitlements" ]]; then
      cp "$entitlements" "$merged_entitlements"
    else
      printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict/></plist>\n' > "$merged_entitlements"
    fi

    for key in com.apple.application-identifier com.apple.developer.team-identifier; do
      val=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:$key" "$profile_plist" 2>/dev/null || true)
      if [[ -n "$val" ]]; then
        /usr/libexec/PlistBuddy -c "Delete :$key" "$merged_entitlements" 2>/dev/null || true
        /usr/libexec/PlistBuddy -c "Add :$key string $val" "$merged_entitlements"
      fi
    done
    entitlements="$merged_entitlements"
  fi

  sign_args=(--force --options runtime --timestamp --sign "$identity")
  if [[ -n "$entitlements" ]]; then
    sign_args+=(--entitlements "$entitlements")
  fi
  codesign "${sign_args[@]}" "$staging"

  if [[ -n "$profile_plist" ]]; then
    # Fail fast if the certificate used by codesign is not in the provisioning profile
    # (prevents ITMS-90284 after uploading to App Store Connect).
    cert_dir="$(mktemp -d "${TMPDIR:-/tmp}/review-ninja-certs.XXXXXX")"
    tmp_files+=("$cert_dir")
    codesign -d --extract-certificates="$cert_dir/cert" "$staging" 2>/dev/null
    python3 - "$profile_plist" "$cert_dir/cert0" <<'PY'
import hashlib, plistlib, sys

profile_path, leaf_path = sys.argv[1], sys.argv[2]
with open(profile_path, "rb") as f:
    profile = plistlib.load(f)
with open(leaf_path, "rb") as f:
    leaf_der = f.read()

leaf_sha1 = hashlib.sha1(leaf_der).hexdigest().upper()
allowed = [hashlib.sha1(c).hexdigest().upper() for c in profile.get("DeveloperCertificates", [])]
if leaf_sha1 not in allowed:
    sys.stderr.write(
        "error: signing certificate does not match provisioning profile (would fail App Store Connect ITMS-90284).\n"
        f"  signed cert SHA-1 : {leaf_sha1}\n"
        f"  profile cert SHA-1: {', '.join(allowed) or '(none)'}\n"
        "Re-run apps/mac/scripts/export-signing-secrets.ts --auto --upload to refresh the provisioning profile.\n"
    )
    sys.exit(1)
PY
  fi
fi

rm -rf "$app"
mv "$staging" "$app"
echo "Built $(pwd)/$app"
