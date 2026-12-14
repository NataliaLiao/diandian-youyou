#!/usr/bin/env python3
"""Pack existing PNG iconset entries into an ICNS container without iconutil services."""
from pathlib import Path
import struct
import sys

source, output = map(Path, sys.argv[1:])
entries = [
    (b"icp4", "icon_16x16.png"),
    (b"icp5", "icon_32x32.png"),
    (b"icp6", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"),
    (b"ic08", "icon_256x256.png"),
    (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"),
]
payload = b""
for kind, name in entries:
    png = (source / name).read_bytes()
    if not png.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"Not a PNG: {name}")
    payload += kind + struct.pack(">I", len(png) + 8) + png
output.write_bytes(b"icns" + struct.pack(">I", len(payload) + 8) + payload)
