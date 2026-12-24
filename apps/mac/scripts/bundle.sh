#!/bin/bash
# Builds "Review Ninja.app" from the Swift package: the release build into
# dist/, or with `bundle.sh debug` the debug build into dist/dev/.
#
# Optional environment variables:
#   MARKETING_VERSION      Overrides CFBundleShortVersionString (e.g. 0.2.0).
#   BUILD_NUMBER           Overrides CFBundleVersion (e.g. 20261202080000).
#   CODESIGN_IDENTITY      Signing identity (defaults to auto-detected
#                          "Apple Development" / "Review Ninja Development" for
#                          debug builds, or "-" for ad-hoc).
#   CODESIGN_ENTITLEMENTS  Entitlements plist passed to codesign when signing
#                          with a real identity (defaults to Resources/ReviewNinja.entitlements).
#   PROVISIONING_PROFILE   Path to a .provisionprofile embedded in Contents/.
#   REVIEW_NINJA_APPSTORE  Set to "1" to build without Sparkle (automatic when
#                          PROVISIONING_PROFILE is set).
#   SPARKLE_FEED_URL       Overrides SUFeedURL for direct-download builds.
#   SPARKLE_PUBLIC_ED_KEY  Overrides SUPublicEDKey for direct-download builds.
#   FX_EMBEDDED_BINARY     Path to an `fx` executable to embed in Contents/Helpers/fx.
#   FX_VERSION             Pins the `fx` release tag downloaded when embedding (defaults to latest).
#   SKIP_EMBEDDED_FX       Set to "1" to skip bundling an embedded `fx` executable.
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

is_appstore="false"
if [[ -n "${PROVISIONING_PROFILE:-}" || "${REVIEW_NINJA_APPSTORE:-0}" == "1" ]]; then
  is_appstore="true"
  export REVIEW_NINJA_APPSTORE=1
else
  export REVIEW_NINJA_APPSTORE=0
fi

mkdir -p "$dir"

in_progress_file="$dir/.dev-build-in-progress"
own_in_progress=0
cleanup_dev_build_in_progress() {
  if [[ "$own_in_progress" == "1" ]]; then
    rm -f "$in_progress_file"
  fi
}

if [[ "$config" == "debug" && "${DEV_WATCH_OWNED_BUILDING:-0}" != "1" ]]; then
  own_in_progress=1
  tmp_building="$in_progress_file.$$"
  printf '%s\n' "$$" > "$tmp_building"
  mv -f "$tmp_building" "$in_progress_file"
  trap cleanup_dev_build_in_progress EXIT
fi

if [[ "${SKIP_SWIFT_BUILD:-0}" != "1" ]]; then
  swift build -c "$config" --product ReviewNinja
fi
build="$(swift build -c "$config" --show-bin-path)"

name="Review Ninja"
app="$dir/$name.app"
stamp="$dir/.dev-bundle-stamp"

detect_dev_identity() {
  local identities
  identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  # Prefer an Apple-signed development cert so macOS Keychain XARA assigns a stable
  # teamid: partition across debug rebuilds (self-signed certs fall back to per-build cdhash).
  local apple_dev
  apple_dev="$(sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' <<< "$identities" | head -n 1)"
  if [[ -n "$apple_dev" ]]; then
    echo "$apple_dev"
    return 0
  fi
  if grep -Fq '"Review Ninja Development"' <<< "$identities"; then
    echo "Review Ninja Development"
    return 0
  fi
  echo "-"
}

dev_local_signing="false"
if [[ -n "${CODESIGN_IDENTITY+x}" ]]; then
  identity="${CODESIGN_IDENTITY:-"-"}"
elif [[ "$config" == "debug" ]]; then
  identity="$(detect_dev_identity)"
  if [[ "$identity" == "-" && -z "${CI:-}" ]]; then
    echo "No local dev signing certificate found; running ./scripts/setup-dev-cert.sh…"
    ./scripts/setup-dev-cert.sh
    identity="$(detect_dev_identity)"
  fi
  if [[ "$identity" != "-" ]]; then
    dev_local_signing="true"
  fi
else
  identity="-"
fi

auto_checks="true"
if [[ "$config" == "debug" ]]; then
  auto_checks="false"
fi

expected_stamp="identity=${identity};appstore=${is_appstore};skip_fx=${SKIP_EMBEDDED_FX:-0};auto_checks=${auto_checks}"

can_incremental_debug() {
  [[ "$config" == "debug" ]] || return 1
  [[ "${FULL_BUNDLE:-0}" != "1" ]] || return 1
  [[ "$is_appstore" == "false" ]] || return 1
  [[ -z "${PROVISIONING_PROFILE:-}" && -z "${MARKETING_VERSION:-}" && -z "${BUILD_NUMBER:-}" ]] || return 1
  [[ -x "$app/Contents/MacOS/$name" ]] || return 1
  [[ -f "$app/Contents/Info.plist" && ! "Resources/Info.plist" -nt "$app/Contents/Info.plist" ]] || return 1
  [[ -d "$app/Contents/Resources/Highlightr_Highlightr.bundle" ]] || return 1
  [[ -d "$app/Contents/Frameworks/Sparkle.framework" ]] || return 1
  [[ -f "$stamp" && "$(cat "$stamp")" == "$expected_stamp" ]] || return 1
  return 0
}

sync_if_newer() {
  local src="$1" dst="$2"
  if [[ ! -e "$dst" ]] || ! cmp -s "$src" "$dst"; then
    cp "$src" "$dst"
  fi
}

write_dev_build_id() {
  [[ "$config" == "debug" ]] || return 0
  local tmp_id="$dir/.dev-build-id.$$"
  printf '%s-%s\n' "$(date +%s)" "$$" > "$tmp_id"
  mv -f "$tmp_id" "$dir/.dev-build-id"
}

if can_incremental_debug; then
  sync_if_newer Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
  sync_if_newer Resources/mermaid.min.js "$app/Contents/Resources/mermaid.min.js"
  sync_if_newer ../web/src/lib/browser-mcp.js "$app/Contents/Resources/browser-mcp.js"
  sync_if_newer ../web/src/lib/mcp-page.html "$app/Contents/Resources/mcp-page.html"
  sync_if_newer ../web/src/lib/mcp-streamdown.bundle.js "$app/Contents/Resources/mcp-streamdown.bundle.js"

  tmp_bin="$app/Contents/MacOS/$name.tmp.$$"
  cp "$build/ReviewNinja" "$tmp_bin"
  if ! otool -l "$tmp_bin" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$tmp_bin"
  fi
  mv -f "$tmp_bin" "$app/Contents/MacOS/$name"
  codesign --force --sign "$identity" "$app"
  write_dev_build_id
  echo "Updated $(pwd)/$app (incremental)"
  exit 0
fi

staging="$dir/$name.app.new"
rm -rf "$staging"
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"

cp "$build/ReviewNinja" "$staging/Contents/MacOS/$name"
cp Resources/Info.plist "$staging/Contents/Info.plist"
cp Resources/AppIcon.icns "$staging/Contents/Resources/AppIcon.icns"
cp Resources/mermaid.min.js "$staging/Contents/Resources/mermaid.min.js"
cp ../web/src/lib/browser-mcp.js "$staging/Contents/Resources/browser-mcp.js"
cp ../web/src/lib/mcp-page.html "$staging/Contents/Resources/mcp-page.html"
cp ../web/src/lib/mcp-streamdown.bundle.js "$staging/Contents/Resources/mcp-streamdown.bundle.js"
cp -R "$build/Highlightr_Highlightr.bundle" "$staging/Contents/Resources/Highlightr_Highlightr.bundle"

embed_fx() {
  [[ "${SKIP_EMBEDDED_FX:-0}" == "1" ]] && return 0

  local target="$staging/Contents/Helpers/fx"
  if [[ -n "${FX_EMBEDDED_BINARY:-}" ]]; then
    if [[ ! -x "$FX_EMBEDDED_BINARY" ]]; then
      echo "error: FX_EMBEDDED_BINARY is not executable: $FX_EMBEDDED_BINARY" >&2
      exit 1
    fi
    mkdir -p "$staging/Contents/Helpers"
    cp "$FX_EMBEDDED_BINARY" "$target"
    chmod 755 "$target"
    return 0
  fi

  local host_arch fx_arch
  host_arch="$(uname -m)"
  case "$host_arch" in
    arm64) fx_arch="aarch64" ;;
    x86_64) fx_arch="x86_64" ;;
    *)
      echo "warning: unsupported arch $host_arch for embedded fx; skipping" >&2
      return 0
      ;;
  esac

  local version="${FX_VERSION:-}"
  if [[ -z "$version" && "$config" == "debug" && "${FORCE_FX_CHECK:-0}" != "1" ]]; then
    local existing_cached
    existing_cached="$(ls -td .build/fx-cache/*-"${fx_arch}"/fx 2>/dev/null | head -n 1 || true)"
    if [[ -n "$existing_cached" && -x "$existing_cached" ]]; then
      mkdir -p "$staging/Contents/Helpers"
      cp "$existing_cached" "$target"
      chmod 755 "$target"
      return 0
    fi
  fi
  if [[ -z "$version" ]]; then
    version="$(curl -fsSL --connect-timeout 5 --max-time 15 https://releases.fx.sh/latest.txt 2>/dev/null | tr -d '[:space:]' || true)"
  fi
  if [[ -z "$version" || ! "$version" =~ ^v[0-9A-Za-z._-]+$ ]]; then
    echo "warning: could not resolve latest fx release; continuing without bundled fx" >&2
    return 0
  fi

  local cache_dir=".build/fx-cache/${version}-${fx_arch}"
  local cached_bin="$cache_dir/fx"
  if [[ ! -x "$cached_bin" ]]; then
    mkdir -p "$cache_dir"
    local archive="$cache_dir/fx.tar.gz"
    if curl -fsSL --connect-timeout 5 --max-time 60 "https://releases.fx.sh/${version}/fx-macos-${fx_arch}.tar.gz" -o "$archive" 2>/dev/null \
      && tar -xzf "$archive" -C "$cache_dir" 2>/dev/null \
      && [[ -f "$cached_bin" ]]; then
      chmod 755 "$cached_bin"
      rm -f "$archive"
    else
      rm -rf "$cache_dir"
      echo "warning: could not download embedded fx ${version}; continuing without bundled fx" >&2
      return 0
    fi
  fi

  mkdir -p "$staging/Contents/Helpers"
  cp "$cached_bin" "$target"
  chmod 755 "$target"
}

embed_fx

if [[ "$is_appstore" == "true" ]]; then
  if otool -L "$staging/Contents/MacOS/$name" | grep -qi "Sparkle"; then
    echo "error: App Store build unexpectedly links Sparkle.framework" >&2
    exit 1
  fi
else
  # Direct-download builds embed Sparkle 2 for automatic updates.
  sparkle_src="$build/Sparkle.framework"
  if [[ ! -d "$sparkle_src" ]]; then
    echo "error: missing $sparkle_src — Sparkle did not build for direct distribution" >&2
    exit 1
  fi
  mkdir -p "$staging/Contents/Frameworks"
  ditto "$sparkle_src" "$staging/Contents/Frameworks/Sparkle.framework"

  if ! otool -l "$staging/Contents/MacOS/$name" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$staging/Contents/MacOS/$name"
  fi

  feed_url="${SPARKLE_FEED_URL:-https://reviewninja.dev/appcast.xml}"
  public_ed_key="${SPARKLE_PUBLIC_ED_KEY:-7GQHzb1q8a0GCR0vffa8afcY5qWJPQbv+N1BOGQGawk=}"

  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $feed_url" "$staging/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $public_ed_key" "$staging/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool $auto_checks" "$staging/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :SUAutomaticallyUpdate bool false" "$staging/Contents/Info.plist"
fi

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
  cleanup_dev_build_in_progress
}
trap cleanup EXIT

sign_sparkle() {
  local fw="$staging/Contents/Frameworks/Sparkle.framework"
  [[ -d "$fw" ]] || return 0
  local base_args=("$@")

  # Sign nested XPC services, helper binaries, and Updater.app inside-out so
  # Apple notarization validates every nested executable with hardened runtime.
  local nested=(
    "$fw/Versions/B/XPCServices/Installer.xpc"
    "$fw/Versions/B/XPCServices/Downloader.xpc"
    "$fw/Versions/B/Autoupdate"
    "$fw/Versions/B/Updater.app"
    "$fw"
  )
  for target in "${nested[@]}"; do
    if [[ -e "$target" ]]; then
      codesign "${base_args[@]}" "$target"
    fi
  done
}

sign_helpers() {
  local helper="$staging/Contents/Helpers/fx"
  [[ -x "$helper" ]] || return 0
  codesign "$@" "$helper"
}

if [[ "$identity" == "-" ]]; then
  # An ad-hoc signature covering Sparkle, helpers, and the whole bundle. Without one a
  # downloaded copy is reported as damaged rather than from an unidentified developer.
  sign_sparkle --force --sign -
  sign_helpers --force --sign -
  codesign --force --sign - "$staging"
elif [[ "$dev_local_signing" == "true" ]]; then
  # Stable local dev certificate: preserves a consistent designated requirement across
  # rebuilds so macOS Keychain ("Always Allow" on WebCrypto / credentials) stops re-prompting.
  sign_sparkle --force --sign "$identity"
  sign_helpers --force --sign "$identity"
  codesign --force --sign "$identity" "$staging"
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

  sign_sparkle --force --options runtime --timestamp --sign "$identity"

  helper_sign_args=(--force --options runtime --timestamp --sign "$identity")
  app_sandboxed="false"
  if [[ "$is_appstore" == "true" ]]; then
    app_sandboxed="true"
  elif [[ -n "$entitlements" && -f "$entitlements" ]]; then
    sandbox_val=$(/usr/libexec/PlistBuddy -c "Print :com.apple.security.app-sandbox" "$entitlements" 2>/dev/null || true)
    if [[ "$sandbox_val" == "true" ]]; then
      app_sandboxed="true"
    fi
  fi
  if [[ "$app_sandboxed" == "true" ]]; then
    helper_sign_args+=(--entitlements "Resources/ReviewNinja-Helper-AppStore.entitlements")
  fi
  sign_helpers "${helper_sign_args[@]}"

  sign_args=(--force --options runtime --timestamp --sign "$identity")
  if [[ -n "$entitlements" ]]; then
    sign_args+=(--entitlements "$entitlements")
  fi
  codesign "${sign_args[@]}" "$staging"

  if [[ "$app_sandboxed" == "true" && -x "$staging/Contents/Helpers/fx" ]]; then
    helper_entitlements="$(codesign -d --entitlements - --xml "$staging/Contents/Helpers/fx" 2>/dev/null || true)"
    if [[ "$helper_entitlements" != *"com.apple.security.app-sandbox"* || "$helper_entitlements" != *"com.apple.security.inherit"* ]]; then
      echo "error: embedded helper fx is missing required App Sandbox inherit entitlements (would fail App Store Connect 90296)." >&2
      exit 1
    fi
  fi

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
if [[ "$config" == "debug" ]]; then
  printf '%s\n' "$expected_stamp" > "$stamp"
  write_dev_build_id
fi
echo "Built $(pwd)/$app"
