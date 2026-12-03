#!/usr/bin/env python3
"""Generate the BMP conformance corpus for images.cr.

PIL writes the standard variants; a hand-rolled writer covers RLE4/
RLE8, top-down rows, 16 bpp 5-5-5 and raw 32 bpp (things PIL cannot
save). Goldens are raw RGBA8 frames with a "w h" header line.
"""
import os
import random
import struct

from PIL import Image

OUT = os.path.join(os.path.dirname(__file__), "..", "test_data")
os.makedirs(OUT, exist_ok=True)


def golden(name, img):
    out = img.convert("RGBA")
    with open(os.path.join(OUT, name + ".golden"), "wb") as f:
        f.write(f"{out.width} {out.height}\n".encode())
        f.write(out.tobytes())
    print("ok", name + ".golden")


def save_pil(img, name):
    path = os.path.join(OUT, name)
    img.save(path, "BMP")
    print("ok", name)
    golden(name, Image.open(path))


def gradient_rgb(w=97, h=61):
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = (x % 256, y % 256, (x + y) % 256)
    return img


def gradient_gray(w=97, h=61):
    img = Image.new("L", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = (x + y) % 256
    return img


# --- PIL-generated -------------------------------------------------------

save_pil(gradient_rgb(), "bmp_rgb24.bmp")
save_pil(gradient_rgb(7, 5), "bmp_odd7x5.bmp")
save_pil(gradient_rgb(15, 17), "bmp_odd15x17.bmp")
save_pil(gradient_rgb(1, 1), "bmp_tiny_1x1.bmp")
save_pil(gradient_gray(), "bmp_gray_pal8.bmp")  # L saves as 8bpp palette BMP
pal = gradient_gray().convert("P")
save_pil(pal, "bmp_pal8.bmp")
pal4 = gradient_gray(33, 31).convert("P")
save_pil(pal4, "bmp_pal4.bmp")  # PIL writes 8bpp for P mode; manual 4bpp below
save_pil(gradient_rgb().convert("RGBA"), "bmp_rgba32.bmp")
noise = Image.new("RGB", (160, 120))
pxn = noise.load()
random.seed(42)
for y in range(120):
    for x in range(160):
        pxn[x, y] = tuple(random.randrange(256) for _ in range(3))
save_pil(noise, "bmp_noise.bmp")

# --- Manual writer -------------------------------------------------------


def write_bmp(name, w, h, bpp, rows, palette=None, top_down=False,
              compression=0, bitfields=None, pixel_offset=None):
    """rows: top-down visual rows, each row packed pixel data of the
    right byte width (without padding; padding added here)."""
    row_size = (w * bpp + 31) // 32 * 4
    palette_bytes = b""
    if palette is not None:
        palette_bytes = b"".join(bytes(c) for c in palette)
    if pixel_offset is None:
        pixel_offset = 14 + 40 + len(palette_bytes) + (len(bitfields) * 4 if bitfields else 0)

    data = bytearray()
    stored = list(reversed(rows)) if not top_down else list(rows)
    if compression in (1, 2):
        data += rows  # RLE payload is pre-built in file order (bytes)
    else:
        for row in stored:
            data += row
            data += b"\x00" * (row_size - len(row))

    header = struct.pack("<IiiHHIIiiII", 40, w if not top_down else w,
                         -h if top_down else h, 1, bpp, compression,
                         len(data), 2835, 2835, 0, 0)
    bf_off_bits = pixel_offset
    file_header = struct.pack("<2sIHHI", b"BM", 14 + 40 + len(palette_bytes) +
                              (12 if bitfields else 0) + len(data), 0, 0, bf_off_bits)
    out = file_header + header
    if bitfields:
        out += b"".join(struct.pack("<I", m) for m in bitfields)
    out += palette_bytes
    out += data
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(out)
    print("ok", name)


def pad_palette(colors, size):
    pal = list(colors) + [(0, 0, 0, 0)] * (size - len(colors))
    # palette entries are BGRX
    return [(c[2], c[1], c[0], 255) for c in pal]


def golden_raw(name, w, h, rgba):
    with open(os.path.join(OUT, name + ".golden"), "wb") as f:
        f.write(f"{w} {h}\n".encode())
        f.write(bytes(rgba))
    print("ok", name + ".golden")


# top-down 24bpp
rows = [b"".join(bytes([y % 256, (x + y) % 256, x % 256]) for x in range(33))
        for y in range(31)]
write_bmp("bmp_topdown24.bmp", 33, 31, 24, rows, top_down=True)
rgba = bytearray()
for y in range(31):
    for x in range(33):
        rgba += bytes([x % 256, (x + y) % 256, y % 256, 255])
golden_raw("bmp_topdown24.bmp", 33, 31, rgba)

# 16bpp 5-5-5 (BI_RGB default)
rows = []
for y in range(31):
    row = bytearray()
    for x in range(33):
        r = (x * 2) % 32
        g = (y * 2) % 32
        b = (x + y) % 32
        v = (r << 10) | (g << 5) | b
        row += struct.pack("<H", v)
    rows.append(bytes(row))
write_bmp("bmp_16bpp.bmp", 33, 31, 16, rows)
def repl5(v):
    return (v << 3) | (v >> 2)  # bit replication to 8 bits

rgba = bytearray()
for y in range(31):
    for x in range(33):
        rgba += bytes([repl5((x * 2) % 32), repl5((y * 2) % 32),
                       repl5((x + y) % 32), 255])
golden_raw("bmp_16bpp.bmp", 33, 31, rgba)

# 32bpp BI_RGB without alpha (reserved byte 0 → opaque)
rows = [b"".join(bytes([y % 256, (x + y) % 256, x % 256, 0]) for x in range(33))
        for y in range(31)]
write_bmp("bmp_32bpp.bmp", 33, 31, 32, rows)
rgba = bytearray()
for y in range(31):
    for x in range(33):
        rgba += bytes([x % 256, (x + y) % 256, y % 256, 255])
golden_raw("bmp_32bpp.bmp", 33, 31, rgba)

# 4bpp palette
PALETTE = [(i * 16, (i * 8) % 256, (i * 4) % 256) for i in range(16)]
rows = []
for y in range(31):
    row = bytearray()
    for x in range(0, 33, 2):
        a = (x + y) % 16
        b = (x + 1 + y) % 16
        row.append((a << 4) | b)
    rows.append(bytes(row))
write_bmp("bmp_pal4_manual.bmp", 33, 31, 4, rows, pad_palette(PALETTE, 16))
rgba = bytearray()
for y in range(31):
    for x in range(33):
        c = PALETTE[(x + y) % 16]
        rgba += bytes([c[0], c[1], c[2], 255])
golden_raw("bmp_pal4_manual.bmp", 33, 31, rgba)

# 1bpp palette
PALETTE1 = [(0, 0, 0), (255, 255, 255)]
rows = []
for y in range(31):
    row = bytearray()
    for x in range(0, 33, 8):
        byte = 0
        for bit in range(8):
            v = (x + bit + y) % 2
            byte = (byte << 1) | v
        row.append(byte)
    rows.append(bytes(row))
write_bmp("bmp_pal1.bmp", 33, 31, 1, rows, pad_palette(PALETTE1, 2))
rgba = bytearray()
for y in range(31):
    for x in range(33):
        v = (x + y) % 2
        rgba += bytes([v * 255, v * 255, v * 255, 255])
golden_raw("bmp_pal1.bmp", 33, 31, rgba)

# RLE8: image = horizontal runs of 8 identical palette indices
PALETTE8 = [(i, (i * 2) % 256, (i * 3) % 256) for i in range(256)]
rle = bytearray()
for y in range(30, -1, -1):  # file order: bottom-up
    x = 0
    while x < 33:
        run = min(8, 33 - x)
        rle += bytes([run, ((x // 8) * 8 + y) % 256])
        x += run
    rle += b"\x00\x00"  # EOL
rle += b"\x00\x01"      # EOB
write_bmp("bmp_rle8.bmp", 33, 31, 8, bytes(rle), pad_palette(PALETTE8, 256),
          compression=1)
rgba = bytearray()
for y in range(31):
    for x in range(33):
        c = PALETTE8[((x // 8) * 8 + y) % 256]
        rgba += bytes([c[0], c[1], c[2], 255])
golden_raw("bmp_rle8.bmp", 33, 31, rgba)

# RLE4: even visual rows use encoded runs (alternating hi/lo nibbles per
# 6-pixel chunk); odd visual rows use absolute mode.
def rle4_even_row(y):
    row = []
    x = 0
    while x < 33:
        x0 = x
        hi = (x0 + y) % 16
        lo = (x0 + 1 + y) % 16
        for k in range(min(6, 33 - x0)):
            row.append(hi if k % 2 == 0 else lo)
        x = x0 + min(6, 33 - x0)
    return row

rle = bytearray()
for y in range(30, -1, -1):  # file order: bottom-up
    if y % 2 == 0:  # even visual rows: encoded runs
        row = rle4_even_row(y)
        x = 0
        while x < 33:
            run = min(6, 33 - x)
            rle += bytes([run, (row[x] << 4) | row[x + 1]])
            x += run
        rle += b"\x00\x00"
    else:  # odd visual rows: absolute mode, 33 nibbles → 17 bytes → pad 18
        nibbles = [(x + y) % 16 for x in range(33)]
        abs_data = bytes((nibbles[i] << 4) | nibbles[i + 1]
                         for i in range(0, 32, 2)) + bytes([nibbles[32] << 4])
        rle += b"\x00\x21"  # escape, count 33 nibbles
        rle += abs_data
        rle += b"\x00"       # pad to an even byte count
        rle += b"\x00\x00"
rle += b"\x00\x01"
write_bmp("bmp_rle4.bmp", 33, 31, 4, bytes(rle), pad_palette(PALETTE, 16),
          compression=2)
rgba = bytearray()
for y in range(31):
    row = rle4_even_row(y) if y % 2 == 0 else [(x + y) % 16 for x in range(33)]
    for x in range(33):
        c = PALETTE[row[x]]
        rgba += bytes([c[0], c[1], c[2], 255])
golden_raw("bmp_rle4.bmp", 33, 31, rgba)

# 32bpp BI_BITFIELDS with alpha mask
bf = [0x00FF0000, 0x0000FF00, 0x000000FF, 0xFF000000]
rows = [b"".join(bytes([y % 256, (x + y) % 256, x % 256, (x * 2) % 256])
                 for x in range(33)) for y in range(31)]
write_bmp("bmp_bitfields32.bmp", 33, 31, 32, rows, compression=3, bitfields=bf)
rgba = bytearray()
for y in range(31):
    for x in range(33):
        rgba += bytes([x % 256, (x + y) % 256, y % 256, (x * 2) % 256])
golden_raw("bmp_bitfields32.bmp", 33, 31, rgba)

# large file for benchmarks
big = Image.new("RGB", (1510, 2048))
pxb = big.load()
random.seed(99)
for y in range(2048):
    for x in range(1510):
        pxb[x, y] = ((x * y) % 256, (x + y) % 256,
                     (x * 2 + y * 3 + random.randrange(8)) % 256)
big.save(os.path.join(OUT, "bmp_real.bmp"), "BMP")
print("ok bmp_real.bmp")

print("done")
