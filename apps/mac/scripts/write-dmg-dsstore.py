#!/usr/bin/env python3
"""Writes a Finder .DS_Store file directly onto a mounted HFS+ DMG volume.

Produces an icon-view Finder window with custom background image, hidden
chrome (no toolbar, sidebar, path bar, or status bar), and exact icon
positions—without needing AppleScript or a GUI Finder session, so it works
deterministically both locally and on headless CI runners.
"""

from __future__ import annotations

import argparse
import os
import plistlib
import struct
import subprocess
import sys
from pathlib import Path

# Seconds between Mac HFS epoch (1904-01-01) and Unix epoch (1970-01-01).
MAC_EPOCH_DELTA = 2082844800


def _pascal_bytes(text: str, field_len: int) -> bytes:
    raw = text.encode("mac_roman", errors="replace")[: field_len - 1]
    return bytes([len(raw)]) + raw + b"\x00" * (field_len - 1 - len(raw))


def _alias_tag(tag: int, payload: bytes) -> bytes:
    pad = b"\x00" if (len(payload) % 2) == 1 else b""
    return struct.pack(">hH", tag, len(payload)) + payload + pad


def make_alias_v2(volume_root: Path, volume_name: str, relative_target: str) -> bytes:
    """Build a Mac Alias Manager v2 record pointing to `relative_target` on `volume_root`."""
    rel = Path(relative_target)
    target = volume_root / rel
    parent = target.parent

    vol_stat = os.stat(volume_root)
    parent_stat = os.stat(parent)
    target_stat = os.stat(target)

    vol_name = volume_name
    filename = target.name
    parent_name = parent.name

    vol_created = int(getattr(vol_stat, "st_birthtime", vol_stat.st_mtime)) + MAC_EPOCH_DELTA
    target_created = int(getattr(target_stat, "st_birthtime", target_stat.st_mtime)) + MAC_EPOCH_DELTA

    # Collect CNIDs of ancestor directories between target and volume root.
    cnids: list[int] = []
    cur = parent
    while cur != volume_root and cur != cur.parent:
        cnids.append(os.stat(cur).st_ino)
        cur = cur.parent

    carbon_parts = [vol_name, *rel.parts]
    carbon_path = ":".join(carbon_parts).encode("mac_roman", errors="replace")

    utf16_name = filename.encode("utf-16-be")
    utf16_vol = vol_name.encode("utf-16-be")

    extras = bytearray()
    extras += _alias_tag(0, parent_name.encode("mac_roman", errors="replace"))
    if cnids:
        extras += _alias_tag(1, b"".join(struct.pack(">I", c) for c in cnids))
    extras += _alias_tag(2, carbon_path)
    extras += _alias_tag(14, struct.pack(">H", len(filename)) + utf16_name)
    extras += _alias_tag(15, struct.pack(">H", len(vol_name)) + utf16_vol)
    extras += _alias_tag(18, str(rel).encode("utf-8"))
    extras += _alias_tag(19, f"/Volumes/{vol_name}".encode("utf-8"))
    extras += struct.pack(">hH", -1, 0)

    # Fixed 150-byte Alias v2 header (excluding trailing tagged extras).
    total_len = 150 + len(extras)
    header = bytearray()
    header += struct.pack(">I", 0)  # app_info
    header += struct.pack(">H", total_len)  # record_size
    header += struct.pack(">H", 2)  # version = 2
    header += struct.pack(">H", 0)  # kind = file
    header += _pascal_bytes(vol_name, 28)  # volume name (28 bytes)
    header += struct.pack(">I", vol_created & 0xFFFFFFFF)
    header += b"H+"  # volume signature
    header += struct.pack(">H", 5)  # volume type: ejectable / disk image
    header += struct.pack(">I", parent_stat.st_ino & 0xFFFFFFFF)
    header += _pascal_bytes(filename, 64)  # filename (64 bytes)
    header += struct.pack(">I", target_stat.st_ino & 0xFFFFFFFF)
    header += struct.pack(">I", target_created & 0xFFFFFFFF)
    header += b"\x00\x00\x00\x00"  # file type
    header += b"\x00\x00\x00\x00"  # file creator
    header += struct.pack(">hh", -1, -1)  # nlvl_from, nlvl_to
    header += struct.pack(">I", 0x00000D02)  # volume attributes
    header += struct.pack(">H", 0)  # volume fsid
    header += b"\x00" * 10  # reserved
    assert len(header) == 150, f"expected 150-byte alias header, got {len(header)}"

    return bytes(header + extras)


def _encode_record(filename: str, code: bytes, data_type: bytes, value: bytes) -> bytes:
    name_utf16 = filename.encode("utf-16-be")
    out = bytearray()
    out += struct.pack(">I", len(name_utf16) // 2)
    out += name_utf16
    out += code
    out += data_type
    if data_type == b"blob":
        out += struct.pack(">I", len(value)) + value
    else:
        out += value
    return bytes(out)


def _write_dsstore_file(path: Path, records: list[tuple[str, bytes, bytes, bytes]]) -> None:
    """Serialize sorted records into a single-leaf Apple .DS_Store Buddy Allocator file."""
    # Finder expects records sorted case-insensitively by filename, then by 4-byte code.
    sorted_records = sorted(records, key=lambda r: (r[0].lower(), r[1]))

    leaf = bytearray()
    leaf += struct.pack(">II", 0, len(sorted_records))  # next=0 (leaf), count
    for filename, code, data_type, value in sorted_records:
        leaf += _encode_record(filename, code, data_type, value)

    # Choose a power-of-two block size for the leaf node (at least 4096 bytes).
    leaf_exp = 12
    while (1 << leaf_exp) < len(leaf):
        leaf_exp += 1
    leaf_size = 1 << leaf_exp
    leaf.extend(b"\x00" * (leaf_size - len(leaf)))

    # Buddy allocator layout (all offsets are relative to byte 4 of the file):
    #   0x0000..0x0020 : Bud1 header (32 bytes, power 5)
    #   0x0800..0x1000 : Block 0 = allocator root table (2048 bytes, power 11)
    #   0x1000..0x1020 : Block 1 = DSDB superblock (32 bytes, power 5)
    #   leaf_offset    : Block 2 = B-tree leaf node (leaf_size bytes, power leaf_exp)
    root_offset = 0x0800
    root_exp = 11
    root_size = 1 << root_exp

    dsdb_offset = 0x1000
    dsdb_exp = 5
    dsdb_size = 1 << dsdb_exp

    leaf_offset = max(0x2000, leaf_size)
    total_alloc = leaf_offset + leaf_size

    # Round total allocator size up to a power of two so free lists stay clean.
    total_exp = 14
    while (1 << total_exp) < total_alloc:
        total_exp += 1
    total_alloc = 1 << total_exp

    block_addrs = [
        root_offset | root_exp,
        dsdb_offset | dsdb_exp,
        leaf_offset | leaf_exp,
    ]

    # Build DSDB superblock (20 bytes padded to 32).
    dsdb = struct.pack(">IIIII", 2, 0, len(sorted_records), 1, leaf_size)
    dsdb += b"\x00" * (dsdb_size - len(dsdb))

    # Compute buddy free lists for all unused regions in [0, total_alloc).
    used = sorted(
        [
            (0, 32),  # Bud1 header
            (root_offset, root_size),
            (dsdb_offset, dsdb_size),
            (leaf_offset, leaf_size),
        ]
    )
    free_lists: list[list[int]] = [[] for _ in range(32)]

    def add_free_range(start: int, end: int) -> None:
        pos = start
        while pos < end:
            # Largest power-of-two aligned block fitting in [pos, end).
            exp = 5
            while (pos & ((1 << (exp + 1)) - 1)) == 0 and pos + (1 << (exp + 1)) <= end:
                exp += 1
            free_lists[exp].append(pos)
            pos += 1 << exp

    cursor = 0
    for u_start, u_size in used:
        if cursor < u_start:
            add_free_range(cursor, u_start)
        cursor = u_start + u_size
    if cursor < total_alloc:
        add_free_range(cursor, total_alloc)

    # Build root allocator table (Block 0).
    root = bytearray()
    root += struct.pack(">II", len(block_addrs), 0)
    for addr in block_addrs:
        root += struct.pack(">I", addr)
    root += b"\x00" * (4 * (256 - len(block_addrs)))
    # Directory (TOC): 1 entry ("DSDB" -> block 1).
    root += struct.pack(">I", 1)
    root += bytes([4]) + b"DSDB" + struct.pack(">I", 1)
    # 32 free lists.
    for fl in free_lists:
        root += struct.pack(">I", len(fl))
        for off in fl:
            root += struct.pack(">I", off)
    assert len(root) <= root_size, f"root block overflow: {len(root)} > {root_size}"
    root.extend(b"\x00" * (root_size - len(root)))

    # Assemble complete file image.
    buf = bytearray(4 + total_alloc)
    # 4-byte alignment magic.
    buf[0:4] = b"\x00\x00\x00\x01"
    # Bud1 header at file offset 4 (allocator offset 0).
    bud1 = struct.pack(">4sIII", b"Bud1", root_offset, root_size, root_offset) + b"\x00" * 16
    buf[4 : 4 + 32] = bud1
    buf[4 + root_offset : 4 + root_offset + root_size] = root
    buf[4 + dsdb_offset : 4 + dsdb_offset + dsdb_size] = dsdb
    buf[4 + leaf_offset : 4 + leaf_offset + leaf_size] = leaf

    path.write_bytes(buf)


def set_custom_icon_flag(volume_root: Path) -> None:
    """Set the kHasCustomIcon bit in com.apple.FinderInfo on the volume root."""
    info = bytearray(32)
    # FinderInfo flags at bytes 8..10 (big-endian uint16): kHasCustomIcon = 0x0400.
    struct.pack_into(">H", info, 8, 0x0400)
    subprocess.run(
        ["/usr/bin/xattr", "-wx", "com.apple.FinderInfo", info.hex(), str(volume_root)],
        check=True,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Write Finder .DS_Store for a DMG volume.")
    parser.add_argument("--volume", required=True, help="Mounted DMG volume path (e.g. /Volumes/Review Ninja)")
    parser.add_argument("--volume-name", default=None, help="Display volume name (defaults to --volume basename)")
    parser.add_argument("--background", required=True, help="Background path relative to volume root")
    parser.add_argument("--app-name", default="Review Ninja.app")
    parser.add_argument("--width", type=int, default=660)
    parser.add_argument("--height", type=int, default=400)
    parser.add_argument("--window-x", type=int, default=200)
    parser.add_argument("--window-y", type=int, default=160)
    parser.add_argument("--icon-size", type=int, default=128)
    parser.add_argument("--text-size", type=int, default=13)
    parser.add_argument("--app-x", type=int, default=180)
    parser.add_argument("--app-y", type=int, default=200)
    parser.add_argument("--apps-x", type=int, default=480)
    parser.add_argument("--apps-y", type=int, default=200)
    parser.add_argument("--custom-volume-icon", action="store_true")
    args = parser.parse_args()

    volume_root = Path(args.volume).resolve()
    if not volume_root.is_dir():
        sys.stderr.write(f"error: volume path does not exist: {volume_root}\n")
        return 1

    bg_path = volume_root / args.background
    if not bg_path.is_file():
        sys.stderr.write(f"error: background image not found: {bg_path}\n")
        return 1

    volume_name = args.volume_name or volume_root.name
    alias_bytes = make_alias_v2(volume_root, volume_name, args.background)

    # Finder's WindowBounds uses Cocoa screen coordinates (origin bottom-left) as
    # "{{x, y}, {width, height}}". Height includes the ~28pt title bar when
    # toolbar/status bar/path bar are all hidden.
    window_height = args.height + 28
    bwsp = plistlib.dumps(
        {
            "ContainerShowSidebar": False,
            "ShowPathbar": False,
            "ShowSidebar": False,
            "ShowStatusBar": False,
            "ShowTabView": False,
            "ShowToolbar": False,
            "SidebarWidth": 0,
            "WindowBounds": f"{{{{{args.window_x}, {args.window_y}}}, {{{args.width}, {window_height}}}}}",
        },
        fmt=plistlib.FMT_BINARY,
    )

    icvp = plistlib.dumps(
        {
            "arrangeBy": "none",
            "backgroundColorBlue": 1.0,
            "backgroundColorGreen": 1.0,
            "backgroundColorRed": 1.0,
            "backgroundImageAlias": alias_bytes,
            "backgroundType": 2,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "gridSpacing": 100.0,
            "iconSize": float(args.icon_size),
            "labelOnBottom": True,
            "showIconPreview": True,
            "showItemInfo": False,
            "textSize": float(args.text_size),
            "viewOptionsVersion": 1,
        },
        fmt=plistlib.FMT_BINARY,
    )

    # Iloc blob: x (uint32 BE), y (uint32 BE), followed by 0xFFFFFFFF 0xFFFF0000.
    def iloc(x: int, y: int) -> bytes:
        return struct.pack(">IIII", x, y, 0xFFFFFFFF, 0xFFFF0000)

    records: list[tuple[str, bytes, bytes, bytes]] = [
        (".", b"bwsp", b"blob", bwsp),
        (".", b"icvp", b"blob", icvp),
        (".", b"vstl", b"type", b"icnv"),
        (args.app_name, b"Iloc", b"blob", iloc(args.app_x, args.app_y)),
        ("Applications", b"Iloc", b"blob", iloc(args.apps_x, args.apps_y)),
    ]

    dsstore_path = volume_root / ".DS_Store"
    _write_dsstore_file(dsstore_path, records)

    if args.custom_volume_icon:
        set_custom_icon_flag(volume_root)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
