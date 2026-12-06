#!/bin/bash
# Packages dist/"Review Ninja.app" into a styled drag-to-Applications disk
# image at dist/Review-Ninja.dmg (or the path passed as the first argument).
# Set CODESIGN_IDENTITY (other than "-") to also code-sign the resulting DMG.
set -euo pipefail
cd "$(dirname "$0")/.."

app="dist/Review Ninja.app"
out="${1:-dist/Review-Ninja.dmg}"
volname="Review Ninja"

if [[ ! -d "$app" ]]; then
  echo "missing $app — run ./scripts/bundle.sh first" >&2
  exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/review-ninja-dmg.XXXXXX")"
staging="$work/staging"
mount_dir="$work/mnt"
rw_dmg="$work/Review-Ninja-rw.dmg"
device=""

cleanup() {
  if [[ -n "$device" ]]; then
    hdiutil detach "$device" -quiet 2>/dev/null || hdiutil detach "$device" -force -quiet 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

mkdir -p "$staging/.background" "$mount_dir"

# Preserve code signatures, symlinks, xattrs, and stapled notarization tickets.
ditto "$app" "$staging/Review Ninja.app"
ln -s /Applications "$staging/Applications"
cp Resources/AppIcon.icns "$staging/.VolumeIcon.icns"

# Render 1x + 2x Retina background artwork into a single HiDPI TIFF.
swift scripts/render-dmg-background.swift "$staging/.background/background.tiff"

# Size the read-write HFS+ image with generous headroom for .DS_Store and HFS+ metadata.
staging_mb=$(du -sm "$staging" | awk '{print $1}')
dmg_mb=$((staging_mb + 32))

hdiutil create \
  -volname "$volname" \
  -srcfolder "$staging" \
  -size "${dmg_mb}m" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -ov \
  "$rw_dmg" >/dev/null

# Mount privately so we can write .DS_Store with real HFS+ CNIDs without touching Finder GUI.
attach_out=$(hdiutil attach \
  -readwrite \
  -noverify \
  -noautoopen \
  -nobrowse \
  -mountpoint "$mount_dir" \
  "$rw_dmg")
device=$(awk '/^\/dev\// {print $1; exit}' <<< "$attach_out")

# Hide support files on the volume.
chflags hidden "$mount_dir/.background" "$mount_dir/.VolumeIcon.icns"

# Write Finder window layout, Retina background alias, icon positions, and custom volume icon flag.
python3 scripts/write-dmg-dsstore.py \
  --volume "$mount_dir" \
  --volume-name "$volname" \
  --background ".background/background.tiff" \
  --app-name "Review Ninja.app" \
  --width 660 \
  --height 400 \
  --icon-size 128 \
  --text-size 13 \
  --app-x 180 \
  --app-y 188 \
  --apps-x 480 \
  --apps-y 188 \
  --custom-volume-icon

# Keep the mounted root clean and flush before detaching.
rm -rf "$mount_dir/.fseventsd" "$mount_dir/.Trashes" 2>/dev/null || true
sync

for _ in 1 2 3 4 5; do
  if hdiutil detach "$device" -quiet 2>/dev/null; then
    device=""
    break
  fi
  sleep 1
done
if [[ -n "$device" ]]; then
  hdiutil detach "$device" -force -quiet
  device=""
fi

mkdir -p "$(dirname "$out")"
rm -f "$out"
hdiutil convert "$rw_dmg" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -o "$out" >/dev/null

if [[ -n "${CODESIGN_IDENTITY:-}" && "${CODESIGN_IDENTITY}" != "-" ]]; then
  codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$out"
fi

case "$out" in
  /*) echo "Built $out" ;;
  *) echo "Built $(pwd)/$out" ;;
esac
