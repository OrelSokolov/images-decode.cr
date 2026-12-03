#!/usr/bin/env python3
"""Generate the QOI conformance corpus for images.cr.

A minimal QOI encoder (spec v1) writes the corpus files; goldens are
the source pixels as RGBA8 with a "w h" header line.
"""
import os
import random
import struct

OUT = os.path.join(os.path.dirname(__file__), "..", "test_data")
os.makedirs(OUT, exist_ok=True)


def qoi_encode(w, h, channels, pixels):
    """pixels: list of (r,g,b[,a]) tuples, row-major."""
    out = bytearray(b"qoif")
    out += struct.pack(">IIBB", w, h, channels, 0)
    index = [(0, 0, 0, 0)] * 64
    prev = (0, 0, 0, 255 if channels == 3 else 0)
    run = 0
    px = list(pixels)

    def flush_run():
        nonlocal run
        while run > 0:
            n = min(run, 62)
            out.append(0xC0 | (n - 1))  # 0b11xxxxxx
            run -= n

    def emit(p):
        nonlocal run, prev
        # canonical encoder order: run, index, diff, luma, rgb/rgba
        if p == prev:
            run += 1
            if run == 62:
                flush_run()
            return
        flush_run()
        i = (p[0] * 3 + p[1] * 5 + p[2] * 7 + p[3] * 11) % 64
        if index[i] == p:
            out.append(i)  # 0b00xxxxxx
        else:
            dr = p[0] - prev[0]
            dg = p[1] - prev[1]
            db = p[2] - prev[2]
            if -2 <= dr <= 1 and -2 <= dg <= 1 and -2 <= db <= 1 and p[3] == prev[3]:
                out.append(0x40 | ((dr + 2) << 4) | ((dg + 2) << 2) | (db + 2))
            elif -32 <= dg <= 31 and -8 <= dr - dg <= 7 and -8 <= db - dg <= 7 and p[3] == prev[3]:
                out.append(0x80 | (dg + 32))
                out.append(((dr - dg + 8) << 4) | (db - dg + 8))
            else:
                out.append(0xFE if p[3] == prev[3] else 0xFF)
                out.extend(p[:3])
                if p[3] != prev[3]:
                    out.append(p[3])
        prev = p

    for p in px:
        p = tuple(p) + ((255,) if channels == 3 else ())[:4 - len(p)]
        emit(p)
    flush_run()
    out += b"\x00" * 7 + b"\x01"
    return bytes(out)


def golden(w, h, pixels, channels):
    out = bytearray(f"{w} {h}\n".encode())
    for p in pixels:
        p = tuple(p) + ((255,) if channels == 3 else ())[:4 - len(p)]
        out += bytes(p)
    return bytes(out)


def save(name, w, h, channels, pixels):
    data = qoi_encode(w, h, channels, pixels)
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(data)
    with open(os.path.join(OUT, name + ".golden"), "wb") as f:
        f.write(golden(w, h, pixels, channels))
    print("ok", name, len(data), "bytes")


# gradient RGB
px = [(x % 256, y % 256, (x + y) % 256) for y in range(61) for x in range(97)]
save("qoi_rgb8.qoi", 97, 61, 3, px)

# gradient RGBA
px = [(x % 256, y % 256, (x + y) % 256, (x * 2) % 256) for y in range(61) for x in range(97)]
save("qoi_rgba8.qoi", 97, 61, 4, px)

# flat run (long runs)
px = [(7, 9, 11)] * 500
save("qoi_flat.qoi", 25, 20, 3, px)

# noise RGB/RGBA (no index hits)
random.seed(42)
px = [(random.randrange(256),) * 3 for _ in range(97 * 61)]
save("qoi_noise_rgb.qoi", 97, 61, 3, px)
px = [tuple(random.randrange(256) for _ in range(4)) for _ in range(97 * 61)]
save("qoi_noise_rgba.qoi", 97, 61, 4, px)

# small luma-ish deltas (smooth gradient → luma opcode)
px = [((x * 7) % 256, (y * 5) % 256, (x + y) % 256) for y in range(31) for x in range(33)]
save("qoi_smooth.qoi", 33, 31, 3, px)

# odd sizes
px = [(x, y, x + y) for y in range(5) for x in range(7)]
save("qoi_odd7x5.qoi", 7, 5, 3, px)
px = [(x, y, x + y, x * y % 256) for y in range(17) for x in range(15)]
save("qoi_odd15x17.qoi", 15, 17, 4, px)

# 1x1
save("qoi_tiny_1x1.qoi", 1, 1, 3, [(10, 20, 30)])

# large photo-like (bench file, golden too — QOI goldens are small-ish)
random.seed(99)
px = []
for y in range(2048):
    for x in range(1510):
        px.append(((x * y) % 256, (x + y) % 256, (x * 2 + y * 3 + random.randrange(8)) % 256))
save("qoi_real.qoi", 1510, 2048, 3, px)

print("done")
