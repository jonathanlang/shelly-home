#!/usr/bin/env python3
"""Rasterize priv/static/images/favicon.svg into the PNG/ICO fallbacks.

Dependency-free on purpose (no ImageMagick/rsvg on the dev Mac and Quick Look
paints the transparent corners white). The SVG is the source of truth: keep
the geometry below in sync with it.

    python3 assets/favicon/generate_rasters.py            # favicon.ico + apple-touch-icon.png
    python3 assets/favicon/generate_rasters.py --icns X   # additionally write the macOS app icon X.icns
"""
import math
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
IMAGES = ROOT / "priv/static/images"

# gradient stops of favicon.svg (dark theme --color-primary / --color-secondary)
START = (0x00, 0xC6, 0xE8)
END = (0xA4, 0x97, 0xEA)
CORNER_RADIUS = 16 / 64  # rx of the rounded square, relative to its size

# heroicons bolt-solid vertices (24x24 box, tiny corner arcs replaced by their end points)
BOLT = [
    (14.615, 1.595), (14.974, 2.447), (12.982, 9.75), (20.25, 9.75), (20.798, 11.012),
    (10.298, 22.262), (9.026, 21.552), (11.018, 14.25), (3.75, 14.25), (3.202, 12.988),
    (13.702, 1.738),
]
# transform="translate(12 12) scale(1.6667)" inside the 64-unit viewBox
BOLT = [((12 + 1.6667 * x) / 64, (12 + 1.6667 * y) / 64) for x, y in BOLT]

def supersample(size):
    """Anti-aliasing matters most on tiny icons; big ones would take ages."""
    return 4 if size <= 64 else (2 if size <= 256 else 1)


def in_rounded_square(u, v):
    """u, v in [0, 1]."""
    r = CORNER_RADIUS
    cx = min(max(u, r), 1 - r)
    cy = min(max(v, r), 1 - r)
    return (u - cx) ** 2 + (v - cy) ** 2 <= r * r


def in_bolt(u, v):
    inside = False
    n = len(BOLT)
    for i in range(n):
        (x1, y1), (x2, y2) = BOLT[i], BOLT[(i + 1) % n]
        if (y1 > v) != (y2 > v):
            x_cross = x1 + (v - y1) * (x2 - x1) / (y2 - y1)
            if u < x_cross:
                inside = not inside
    return inside


def gradient(u, v):
    t = (u + v) / 2  # objectBoundingBox gradient from (0,0) to (1,1)
    return tuple(START[i] + (END[i] - START[i]) * t for i in range(3))


def render(size):
    ss = supersample(size)
    rows = []
    for py in range(size):
        row = bytearray()
        for px in range(size):
            covered = 0
            rgb = [0.0, 0.0, 0.0]
            for sy in range(ss):
                for sx in range(ss):
                    u = (px + (sx + 0.5) / ss) / size
                    v = (py + (sy + 0.5) / ss) / size
                    if not in_rounded_square(u, v):
                        continue
                    covered += 1
                    color = (255, 255, 255) if in_bolt(u, v) else gradient(u, v)
                    for i in range(3):
                        rgb[i] += color[i]
            samples = ss * ss
            if covered:
                row += bytes(round(c / covered) for c in rgb)
                row.append(round(255 * covered / samples))
            else:
                row += b"\0\0\0\0"
        rows.append(bytes(row))
    return rows


def png(size, rows):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    raw = b"".join(b"\0" + r for r in rows)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def ico(images):
    """PNG-in-ICO container, understood by every current browser."""
    header = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries, blobs = b"", b""
    for size, data in images:
        entries += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(data), offset)
        blobs += data
        offset += len(data)
    return header + entries + blobs


def icns(target):
    """Build a macOS .icns via iconutil from a freshly rendered iconset."""
    with tempfile.TemporaryDirectory() as tmp:
        iconset = pathlib.Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for base in (16, 32, 128, 256, 512):
            (iconset / f"icon_{base}x{base}.png").write_bytes(png(base, render(base)))
            (iconset / f"icon_{base}x{base}@2x.png").write_bytes(png(base * 2, render(base * 2)))
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(target)], check=True)
    print(f"icns: {target} ({pathlib.Path(target).stat().st_size} bytes)")


if __name__ == "__main__":
    if "--icns" in sys.argv:
        icns(pathlib.Path(sys.argv[sys.argv.index("--icns") + 1]))
    else:
        pngs = {size: png(size, render(size)) for size in (16, 32, 48, 180)}
        (IMAGES / "apple-touch-icon.png").write_bytes(pngs[180])
        (ROOT / "priv/static/favicon.ico").write_bytes(ico([(s, pngs[s]) for s in (16, 32, 48)]))
        for size, data in pngs.items():
            print(f"{size}px: {len(data)} bytes")
