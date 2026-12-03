#!/usr/bin/env python3
"""Generate the PNG conformance corpus for images.cr.

Two sources:
  - PIL: realistic encoder output (adaptive per-row filters, zlib).
  - A tiny hand-rolled PNG writer: exotic bit depths (gray 1/2/4/16,
    palette 1/2/4/8, RGB/RGBA/gray+alpha 16), tRNS, forced filter
    types and Adam7 — things PIL cannot save.

Goldens (test_data/*.golden) are raw RGBA8 frames with a "w h" header
line, computed from the source pixels (16-bit channels are reduced
with >>8, matching png_set_strip_16 / zune-png / Wuffs).
"""
import os
import random
import struct
import zlib

from PIL import Image

OUT = os.path.join(os.path.dirname(__file__), "..", "test_data")
os.makedirs(OUT, exist_ok=True)

ADAM7 = [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4),
         (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]


def chunk(ctype, data):
    return (struct.pack(">I", len(data)) + ctype + data +
            struct.pack(">I", zlib.crc32(ctype + data) & 0xFFFFFFFF))


def channels(color_type):
    return {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[color_type]


def pack_row(values, depth):
    """Pack integer pixel-channel values MSB-first (single-channel)."""
    if depth == 8:
        return bytes(values)
    if depth == 16:
        out = bytearray()
        for v in values:
            out += struct.pack(">H", v)
        return bytes(out)
    acc = 0
    nbits = 0
    out = bytearray()
    for v in values:
        acc = (acc << depth) | v
        nbits += depth
        while nbits >= 8:
            nbits -= 8
            out.append((acc >> nbits) & 0xFF)
    if nbits:
        out.append((acc << (8 - nbits)) & 0xFF)
    return bytes(out)


def unpack_row(row, depth):
    if depth == 8:
        return list(row)
    vals = []
    acc = 0
    nbits = 0
    for b in row:
        acc = (acc << 8) | b
        nbits += 8
        while nbits >= depth:
            nbits -= depth
            vals.append((acc >> nbits) & ((1 << depth) - 1))
    return vals


def apply_filter(f, row, prev, bpp):
    """Forward PNG filter (for the forced-filter corpus files)."""
    out = bytearray(len(row))
    for i in range(len(row)):
        a = row[i - bpp] if i >= bpp else 0
        b = prev[i] if prev else 0
        c = prev[i - bpp] if (prev and i >= bpp) else 0
        if f == 1:
            pred = a
        elif f == 2:
            pred = b
        elif f == 3:
            pred = (a + b) // 2
        else:
            p = a + b - c
            pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
            pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
        out[i] = (row[i] - pred) & 0xFF
    return bytes(out)


def write_png(path, w, h, color_type, depth, rows, palette=None, trns=None,
              interlace=False, filters=None, zlib_level=9, zlib_strategy=None):
    """rows: per-image-row packed channel data (no filter bytes).
    filters: per-row filter type override (list of ints or single int)."""
    if filters is None:
        filters = 0
    if isinstance(filters, int):
        filters = [filters] * h

    def filtered(rows_in):
        raw = bytearray()
        prev = None
        for row, f in zip(rows_in, filters):
            bpp = max(1, (channels(color_type) * depth) // 8)
            raw.append(f)
            raw += apply_filter(f, row, prev, bpp) if f else row
            prev = row
        return bytes(raw)

    if not interlace:
        raw = filtered(rows)
    else:
        raw = bytearray()
        for (x0, y0, dx, dy) in ADAM7:
            pw = (w - x0 + dx - 1) // dx
            ph = (h - y0 + dy - 1) // dy
            if pw == 0 or ph == 0:
                continue
            pass_rows = []
            for j in range(ph):
                y = y0 + j * dy
                if channels(color_type) == 1:
                    vals = unpack_row(rows[y], depth)
                    sub = vals[x0::dx][:pw]
                    pass_rows.append(pack_row(sub, depth))
                else:
                    nbytes = channels(color_type) * depth // 8
                    sub = bytearray()
                    for x in range(x0, x0 + pw * dx, dx):
                        sub += rows[y][x * nbytes:(x + 1) * nbytes]
                    pass_rows.append(bytes(sub))
            raw += filtered(pass_rows)

    sig = b"\x89PNG\r\n\x1a\n"
    ihdr = struct.pack(">IIBBBBB", w, h, depth, color_type, 0, 0,
                       1 if interlace else 0)
    out = sig + chunk(b"IHDR", ihdr)
    if palette is not None:
        out += chunk(b"PLTE", palette)
    if trns is not None:
        out += chunk(b"tRNS", trns)
    co = zlib.compressobj(zlib_level, zlib.DEFLATED, 15, 9,
                          zlib_strategy if zlib_strategy is not None else zlib.Z_DEFAULT_STRATEGY)
    out += chunk(b"IDAT", co.compress(raw) + co.flush())
    out += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(out)
    print("ok", os.path.basename(path))


def golden(path, w, h, rgba):
    with open(path, "wb") as f:
        f.write(f"{w} {h}\n".encode())
        f.write(bytes(rgba))
    print("ok", os.path.basename(path))


def flat_rgba_from_gray(w, h, gray_fn, depth, trns_value=None):
    """gray_fn(x, y) -> sample at native depth. Returns RGBA8 list."""
    out = bytearray()
    scale = 255 // ((1 << depth) - 1) if depth < 8 else 1
    for y in range(h):
        for x in range(w):
            v = gray_fn(x, y)
            g = (v * scale) if depth < 8 else (v >> 8)
            a = 0 if (trns_value is not None and v == trns_value) else 255
            out += bytes([g, g, g, a])
    return out


def flat_rgba(w, h, px_fn):
    out = bytearray()
    for y in range(h):
        for x in range(w):
            out += bytes(px_fn(x, y))
    return out


# --- PIL-generated files (realistic encoder output) --------------------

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


def noise(w, h, mode="RGB", seed=42):
    random.seed(seed)
    img = Image.new(mode, (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            if mode == "RGB":
                px[x, y] = (random.randrange(256),) * 3
            elif mode == "RGBA":
                px[x, y] = tuple(random.randrange(256) for _ in range(4))
            else:
                px[x, y] = random.randrange(256)
    return img


def save_pil(img, name, golden_too=True, **kw):
    path = os.path.join(OUT, name)
    img.save(path, "PNG", **kw)
    print("ok", name)
    if golden_too:
        out = img if img.mode == "RGBA" else img.convert("RGBA")
        if img.mode in ("P", "1"):
            out = img.convert("RGBA")
        golden(os.path.join(OUT, name + ".golden"), out.width, out.height,
               out.tobytes())


save_pil(gradient_rgb(), "png_rgb8.png")
save_pil(gradient_rgb(), "png_rgb8_i.png", interlace=True)
save_pil(gradient_rgb(), "png_zlib0.png", compress_level=0)
save_pil(gradient_rgb(), "png_zlib_fixed.png", compress_level=6)
save_pil(gradient_gray(), "png_gray8.png")
save_pil(gradient_gray(33, 31).convert("1"), "png_gray1.png")

# 16-bit gray via I;16 (PIL cannot save 16-bit RGB/RGBA — manual below).
g16 = Image.new("I;16", (97, 61))
px16 = g16.load()
for y in range(61):
    for x in range(97):
        px16[x, y] = ((x + y) % 256) * 257
g16.save(os.path.join(OUT, "png_gray16.png"), "PNG")
print("ok png_gray16.png")
rgba16 = bytearray()
for y in range(61):
    for x in range(97):
        v = ((x + y) % 256) * 257
        hi = v >> 8
        rgba16 += bytes([hi, hi, hi, 255])
golden(os.path.join(OUT, "png_gray16.png.golden"), 97, 61, rgba16)

save_pil(gradient_gray().convert("RGB").quantize(colors=64), "png_pal8.png")
la = Image.new("LA", (97, 61))
pxla = la.load()
for y in range(61):
    for x in range(97):
        pxla[x, y] = ((x + y) % 256, (x * 2) % 256)
save_pil(la, "png_ga8.png")
save_pil(la, "png_ga8_i.png", interlace=True)
save_pil(gradient_rgb().convert("RGBA"), "png_rgba8.png")
save_pil(gradient_rgb().convert("RGBA"), "png_rgba8_i.png", interlace=True)
save_pil(gradient_rgb(7, 5), "png_odd7x5.png")
save_pil(gradient_rgb(7, 5), "png_odd7x5_i.png", interlace=True)
save_pil(gradient_rgb(15, 17), "png_odd15x17.png")
save_pil(gradient_rgb(1, 1), "png_tiny_1x1.png")
save_pil(noise(160, 120), "png_noise_rgb.png")
save_pil(noise(160, 120, "RGBA"), "png_noise_rgba.png")
save_pil(gradient_rgb(257, 189), "png_big_rgb.png")

# tRNS variants (PIL applies tRNS on RGBA conversion).
pal = gradient_gray().convert("RGB").quantize(colors=64)
pal.save(os.path.join(OUT, "png_trns_pal.png"), "PNG", transparency=7)
print("ok png_trns_pal.png")
t = Image.open(os.path.join(OUT, "png_trns_pal.png")).convert("RGBA")
golden(os.path.join(OUT, "png_trns_pal.png.golden"), t.width, t.height, t.tobytes())

tg = gradient_gray(33, 31)
tg.save(os.path.join(OUT, "png_trns_gray.png"), "PNG", transparency=100)
print("ok png_trns_gray.png")
t = Image.open(os.path.join(OUT, "png_trns_gray.png")).convert("RGBA")
golden(os.path.join(OUT, "png_trns_gray.png.golden"), t.width, t.height, t.tobytes())

tr = gradient_rgb(33, 31)
tr.save(os.path.join(OUT, "png_trns_rgb.png"), "PNG", transparency=(16, 32, 48))
print("ok png_trns_rgb.png")
t = Image.open(os.path.join(OUT, "png_trns_rgb.png")).convert("RGBA")
golden(os.path.join(OUT, "png_trns_rgb.png.golden"), t.width, t.height, t.tobytes())

# Large photo-like file for benchmarks (no golden — 12 MB).
big = Image.new("RGB", (1510, 2048))
pxb = big.load()
random.seed(99)
for y in range(2048):
    for x in range(1510):
        pxb[x, y] = ((x * y) % 256, (x + y) % 256,
                     (x * 2 + y * 3 + random.randrange(8)) % 256)
big.save(os.path.join(OUT, "png_real.png"), "PNG")
print("ok png_real.png")

# --- Manual files: exotic depths, filters, 16-bit color ---------------

def gray_rows(w, h, depth, fn):
    return [pack_row([fn(x, y) for x in range(w)], depth) for y in range(h)]


# gray 2-bit and 4-bit (33x31, odd)
for depth in (2, 4):
    maxv = (1 << depth) - 1
    rows = gray_rows(33, 31, depth, lambda x, y: (x + y) % (maxv + 1))
    name = f"png_gray{depth}.png"
    write_png(os.path.join(OUT, name), 33, 31, 0, depth, rows)
    golden(os.path.join(OUT, name + ".golden"), 33, 31,
           flat_rgba_from_gray(33, 31, lambda x, y: (x + y) % (maxv + 1), depth))

# gray 2-bit with tRNS
rows = gray_rows(33, 31, 2, lambda x, y: (x + y) % 4)
write_png(os.path.join(OUT, "png_gray2_trns.png"), 33, 31, 0, 2, rows,
          trns=struct.pack(">H", 2))
golden(os.path.join(OUT, "png_gray2_trns.png.golden"), 33, 31,
       flat_rgba_from_gray(33, 31, lambda x, y: (x + y) % 4, 2, trns_value=2))

# palette 1/2/4/8-bit
PALETTE = bytes([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0,
                 0, 255, 255, 255, 0, 255, 128, 128, 128, 32, 64, 128])
for depth in (1, 2, 4, 8):
    n = min(len(PALETTE) // 3, 1 << depth)
    rows = gray_rows(33, 31, depth, lambda x, y: (x * 31 + y) % n)
    name = f"png_pal{depth}.png"
    write_png(os.path.join(OUT, name), 33, 31, 3, depth, rows, palette=PALETTE)
    out = bytearray()
    for y in range(31):
        for x in range(33):
            v = (x * 31 + y) % n
            out += PALETTE[v * 3:v * 3 + 3] + b"\xff"
    golden(os.path.join(OUT, name + ".golden"), 33, 31, out)

# palette 4-bit with tRNS (entries 1 and 5 transparent)
rows = gray_rows(33, 31, 4, lambda x, y: (x + y) % 8)
trns = bytes(0 if v in (1, 5) else 255 for v in range(8))
write_png(os.path.join(OUT, "png_pal4_trns.png"), 33, 31, 3, 4, rows,
          palette=PALETTE, trns=trns)
out = bytearray()
for y in range(31):
    for x in range(33):
        v = (x + y) % 8
        out += PALETTE[v * 3:v * 3 + 3] + bytes([0 if v in (1, 5) else 255])
golden(os.path.join(OUT, "png_pal4_trns.png.golden"), 33, 31, out)

# 16-bit RGB / RGBA / gray+alpha
def rgb16_rows(w, h):
    return [b"".join(struct.pack(">HHH", (x * 3) % 65536, (y * 5) % 65536,
                                 ((x + y) * 257) % 65536)
                     for x in range(w)) for y in range(h)]
write_png(os.path.join(OUT, "png_rgb16.png"), 33, 31, 2, 16, rgb16_rows(33, 31))
out = bytearray()
for y in range(31):
    for x in range(33):
        out += bytes([(x * 3) % 65536 >> 8, (y * 5) % 65536 >> 8,
                      ((x + y) * 257) % 65536 >> 8, 255])
golden(os.path.join(OUT, "png_rgb16.png.golden"), 33, 31, out)

def rgba16_rows(w, h):
    return [b"".join(struct.pack(">HHHH", (x * 3) % 65536, (y * 5) % 65536,
                                 ((x + y) * 257) % 65536, (x * 257) % 65536)
                     for x in range(w)) for y in range(h)]
write_png(os.path.join(OUT, "png_rgba16.png"), 33, 31, 6, 16, rgba16_rows(33, 31))
out = bytearray()
for y in range(31):
    for x in range(33):
        out += bytes([(x * 3) % 65536 >> 8, (y * 5) % 65536 >> 8,
                      ((x + y) * 257) % 65536 >> 8, (x * 257) % 65536 >> 8])
golden(os.path.join(OUT, "png_rgba16.png.golden"), 33, 31, out)

def ga16_rows(w, h):
    return [b"".join(struct.pack(">HH", ((x + y) * 257) % 65536,
                                 (x * 257) % 65536)
                     for x in range(w)) for y in range(h)]
write_png(os.path.join(OUT, "png_ga16.png"), 33, 31, 4, 16, ga16_rows(33, 31))
out = bytearray()
for y in range(31):
    for x in range(33):
        g = ((x + y) * 257) % 65536 >> 8
        out += bytes([g, g, g, (x * 257) % 65536 >> 8])
golden(os.path.join(OUT, "png_ga16.png.golden"), 33, 31, out)

# every filter type on an RGB8 image
for f in range(5):
    rows = [bytes([(x + y * 3 + c) % 256 for c in range(0, 3 * 97, 3)][:97])
            for y in range(31)]
    # build proper 3-byte-per-pixel rows
    rows = [b"".join(bytes([(x * 3 + c + y) % 256 for c in range(3)])
                     for x in range(97)) for y in range(31)]
    name = f"png_filter{f}.png"
    write_png(os.path.join(OUT, name), 97, 31, 2, 8, rows, filters=f)
    out = bytearray()
    for y in range(31):
        for x in range(97):
            out += bytes([(x * 3 + c + y) % 256 for c in range(3)]) + b"\xff"
    golden(os.path.join(OUT, name + ".golden"), 97, 31, out)

# interlaced manual (palette 4-bit, exercises scattered expansion)
rows = gray_rows(33, 31, 4, lambda x, y: (x + y) % 8)
write_png(os.path.join(OUT, "png_pal4_i.png"), 33, 31, 3, 4, rows,
          palette=PALETTE, interlace=True)
out = bytearray()
for y in range(31):
    for x in range(33):
        v = (x + y) % 8
        out += PALETTE[v * 3:v * 3 + 3] + b"\xff"
golden(os.path.join(OUT, "png_pal4_i.png.golden"), 33, 31, out)

# interlaced gray16
rows = gray_rows(33, 31, 16, lambda x, y: ((x + y) % 256) * 257)
write_png(os.path.join(OUT, "png_gray16_i.png"), 33, 31, 0, 16, rows,
          interlace=True)
golden(os.path.join(OUT, "png_gray16_i.png.golden"), 33, 31,
       flat_rgba_from_gray(33, 31, lambda x, y: ((x + y) % 256) * 257, 16))

# tiny odd interlaced rgba
def rgba_rows(w, h):
    return [b"".join(bytes([x % 256, y % 256, (x + y) % 256, (x * 2) % 256])
                     for x in range(w)) for y in range(h)]
write_png(os.path.join(OUT, "png_odd7x5_ia.png"), 7, 5, 6, 8, rgba_rows(7, 5),
          interlace=True)
golden(os.path.join(OUT, "png_odd7x5_ia.png.golden"), 7, 5,
       flat_rgba(7, 5, lambda x, y: (x % 256, y % 256, (x + y) % 256, (x * 2) % 256)))

print("done")
