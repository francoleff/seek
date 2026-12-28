#!/usr/bin/env python3
"""Draw Seek's magnifying-glass mark and write a Windows .ico.

The geometry matches native/make_icon.swift. Run from the repo root:

    python3 native/make_icon.py
"""

import struct
import sys
import zlib
from pathlib import Path


def clamp(v):
    return 0 if v < 0 else 255 if v > 255 else int(v)


def blend(dst, src, cover):
    if cover <= 0:
        return dst
    if cover >= 1:
        return src
    return tuple(clamp(d + (s - d) * cover) for d, s in zip(dst, src))


def rounded_cover(x, y, size):
    inset = size * 0.06
    radius = size * 0.22
    left, top = inset, inset
    right, bottom = size - inset, size - inset
    cx = min(max(x, left + radius), right - radius)
    cy = min(max(y, top + radius), bottom - radius)
    if x < left or x > right or y < top or y > bottom:
        return 0
    # Corner test: if in a corner square, use the circle.
    in_corner_x = x < left + radius or x > right - radius
    in_corner_y = y < top + radius or y > bottom - radius
    if in_corner_x and in_corner_y:
        dist = ((x - cx) ** 2 + (y - cy) ** 2) ** 0.5 - radius
        return max(0, min(1, 0.5 - dist))
    return 1


def stroke_circle(x, y, cx, cy, rx, ry, width):
    if rx <= 0 or ry <= 0:
        return 0
    nx = (x - cx) / rx
    ny = (y - cy) / ry
    dist = abs((nx * nx + ny * ny) ** 0.5 - 1) * min(rx, ry)
    return max(0, min(1, (width * 0.5) - dist + 0.5))


def stroke_line(x, y, x0, y0, x1, y1, width):
    vx, vy = x1 - x0, y1 - y0
    length = (vx * vx + vy * vy) ** 0.5 or 1
    t = ((x - x0) * vx + (y - y0) * vy) / (length * length)
    t = 0 if t < 0 else 1 if t > 1 else t
    px, py = x0 + t * vx, y0 + t * vy
    dist = ((x - px) ** 2 + (y - py) ** 2) ** 0.5
    cap = width * 0.5
    return max(0, min(1, cap - dist + 0.5))


def draw(size):
    plate = (28, 31, 36, 255)
    ink = (237, 240, 245, 255)
    pixels = bytearray(size * size * 4)
    inset = size * 0.22
    lens_cx = inset + size * 0.23
    lens_cy = inset + size * 0.04 + size * 0.23
    lens_r = size * 0.23
    width = max(2, size * 0.055)
    handle_w = max(2.4, size * 0.07)
    # Swift's origin is the bottom-left, so the handle's Y values are flipped here.
    x0, y0 = size * 0.58, size * 0.66
    x1, y1 = size * 0.76, size * 0.82
    for y in range(size):
        for x in range(size):
            cover = rounded_cover(x + 0.5, y + 0.5, size)
            colour = (0, 0, 0, 0)
            if cover > 0:
                colour = blend(colour, plate, cover)
            mark = stroke_circle(x + 0.5, y + 0.5, lens_cx, lens_cy, lens_r, lens_r, width)
            mark = max(mark, stroke_line(x + 0.5, y + 0.5, x0, y0, x1, y1, handle_w))
            if mark > 0:
                colour = blend(colour, ink, mark)
            i = (y * size + x) * 4
            pixels[i:i + 4] = bytes(colour)
    return bytes(pixels)


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def png(size, rgba):
    raw = b"".join(b"\x00" + rgba[y * size * 4:(y + 1) * size * 4] for y in range(size))
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def ico(images):
    count = len(images)
    out = struct.pack("<HHH", 0, 1, count)
    offset = 6 + 16 * count
    directory = b""
    body = b""
    for size, blob in images:
        entry_size = 0 if size >= 256 else size
        directory += struct.pack("<BBBBHHII", entry_size, entry_size, 0, 0, 1, 32, len(blob), offset)
        offset += len(blob)
        body += blob
    return out + directory + body


def main():
    root = Path(__file__).resolve().parents[1]
    dest = Path(sys.argv[1]) if len(sys.argv) > 1 else root / "app" / "seek.ico"
    images = []
    for size in (16, 24, 32, 48, 64, 128, 256):
        images.append((size, png(size, draw(size))))
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(ico(images))
    print(f"Wrote {dest} ({dest.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
