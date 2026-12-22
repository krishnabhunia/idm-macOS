#!/usr/bin/env python3
"""Draws the app icon: a white arrow going down onto a tray, on a green rounded square.

Usage: make-icon.py <folder.iconset>
Writes every size `iconutil` needs. Uses only the Python that comes with Xcode.
"""

import math
import pathlib
import struct
import sys
import zlib

GREEN = (0x0B, 0x6B, 0x5D)
# Coordinates on a 1024 x 1024 canvas. macOS icons leave a margin of 100 around the square.
SQUARE = (100, 100, 924, 924, 185)
ARROW_SHAFT = (476, 292, 548, 560, 0)
ARROW_HEAD = ((364, 520), (660, 520), (512, 668))
TRAY = ((300, 640), (300, 748), (724, 748), (724, 640))
TRAY_WIDTH = 72


def rounded_box(x, y, box):
    """Distance to the edge: negative inside."""
    left, top, right, bottom, radius = box
    dx = abs(x - (left + right) / 2) - (right - left) / 2 + radius
    dy = abs(y - (top + bottom) / 2) - (bottom - top) / 2 + radius
    return math.hypot(max(dx, 0), max(dy, 0)) + min(max(dx, dy), 0) - radius


def to_segment(x, y, a, b):
    length = (b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2
    t = max(0, min(1, ((x - a[0]) * (b[0] - a[0]) + (y - a[1]) * (b[1] - a[1])) / length))
    return math.hypot(x - a[0] - t * (b[0] - a[0]), y - a[1] - t * (b[1] - a[1]))


def triangle(x, y, corners):
    pairs = list(zip(corners, corners[1:] + corners[:1]))
    distance = min(to_segment(x, y, a, b) for a, b in pairs)
    sides = [(b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0]) for a, b in pairs]
    return -distance if min(sides) >= 0 or max(sides) <= 0 else distance


def picture(size):
    """Rows of RGBA bytes, with edges smoothed over one pixel."""
    scale = 1024 / size
    rows = []
    for row in range(size):
        line = bytearray()
        for column in range(size):
            x, y = (column + 0.5) * scale, (row + 0.5) * scale
            square = coverage(rounded_box(x, y, SQUARE), scale)
            white = 0
            if square:
                tray = min(to_segment(x, y, a, b) for a, b in zip(TRAY, TRAY[1:])) - TRAY_WIDTH / 2
                white = coverage(min(tray, rounded_box(x, y, ARROW_SHAFT), triangle(x, y, ARROW_HEAD)), scale)
            line += bytes(round(channel + (255 - channel) * white) for channel in GREEN)
            line.append(round(255 * square))
        rows.append(bytes(line))
    return rows


def coverage(distance, scale):
    return max(0, min(1, 0.5 - distance / scale))


def png(size):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    pixels = b"".join(b"\0" + row for row in picture(size))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
            + chunk(b"sRGB", b"\0") + chunk(b"IDAT", zlib.compress(pixels, 9)) + chunk(b"IEND", b""))


def main():
    folder = pathlib.Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    pictures = {size: png(size) for size in (16, 32, 64, 128, 256, 512, 1024)}
    for points in (16, 32, 128, 256, 512):
        (folder / f"icon_{points}x{points}.png").write_bytes(pictures[points])
        (folder / f"icon_{points}x{points}@2x.png").write_bytes(pictures[points * 2])


if __name__ == "__main__":
    main()
