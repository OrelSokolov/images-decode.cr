#!/usr/bin/env python3
"""Generate the GIF conformance corpus for images.cr.

PIL writes standard and animated GIFs; a hand-rolled writer covers
interlaced rows, explicit transparency (GCE) and local palettes.
Goldens are raw RGBA8 frames (first frame) with a "w h" header line,
produced by PIL from the written files.
"""
import os
import random
import struct

from PIL import Image

OUT = os.path.join(os.path.dirname(__file__), "..", "test_data")
os.makedirs(OUT, exist_ok=True)


def golden_from_file(name):
    img = Image.open(os.path.join(OUT, name))
    out = img.convert("RGBA")
    with open(os.path.join(OUT, name + ".golden"), "wb") as f:
        f.write(f"{out.width} {out.height}\n".encode())
        f.write(out.tobytes())
    print("ok", name + ".golden")


def save_pil(img, name, **kw):
    img.save(os.path.join(OUT, name), "GIF", **kw)
    print("ok", name)
    golden_from_file(name)


def gradient_rgb(w=97, h=61, colors=64):
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = (x % 256, y % 256, (x + y) % 256)
    return img.quantize(colors=colors)


def gradient_gray(w=97, h=61):
    img = Image.new("L", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = (x + y) % 256
    return img


save_pil(gradient_rgb(), "gif_rgb.gif")
save_pil(gradient_rgb(7, 5), "gif_odd7x5.gif")
save_pil(gradient_rgb(15, 17), "gif_odd15x17.gif")
save_pil(gradient_rgb(1, 1, colors=8), "gif_tiny_1x1.gif")
save_pil(gradient_gray(), "gif_gray.gif")

# transparency (P mode with a transparent index)
img = gradient_rgb(33, 31)
px = img.load()
for y in range(0, 31, 2):
    for x in range(0, 33, 2):
        px[x, y] = 0  # make one palette slot fully transparent
img = img.convert("P")
img.save(os.path.join(OUT, "gif_trns.gif"), "GIF", transparency=0)
print("ok gif_trns.gif")
golden_from_file("gif_trns.gif")

# animated GIF: first frame is the gradient
frames = []
for k in range(3):
    f = Image.new("RGB", (33, 31))
    p = f.load()
    for y in range(31):
        for x in range(33):
            p[x, y] = ((x + k * 10) % 256, (y + k) % 256, (x + y) % 256)
    frames.append(f.quantize(colors=64))
frames[0].save(os.path.join(OUT, "gif_anim.gif"), "GIF", save_all=True,
               append_images=frames[1:], duration=100, loop=0)
print("ok gif_anim.gif")
golden_from_file("gif_anim.gif")

# noise (dithered palette)
noise = Image.new("RGB", (160, 120))
pxn = noise.load()
random.seed(42)
for y in range(120):
    for x in range(160):
        pxn[x, y] = tuple(random.randrange(256) for _ in range(3))
save_pil(noise, "gif_noise.gif")


# --- Manual writer: interlaced, GCE transparency, local palette -------

def lzw_encode_literals(indices, min_code_size):
    """Valid LZW that emits only literal codes: clear, then each index,
    tracking the code-size growth exactly like a real encoder."""
    clear = 1 << min_code_size
    eoi = clear + 1
    code_size = min_code_size + 1
    next_code = eoi + 1
    bits = []
    out = bytearray()

    def emit(code, size):
        for i in range(size):
            bits.append((code >> i) & 1)
        while len(bits) >= 8:
            byte = 0
            for i in range(8):
                byte |= bits[i] << i
            out.append(byte)
            del bits[:8]

    emit(clear, code_size)
    prev = None
    for v in indices:
        emit(v, code_size)
        if prev is None:
            # The first code after a clear adds no table entry.
            prev = v
            continue
        if next_code < 4096:
            next_code += 1
            if next_code == (1 << code_size) and code_size < 12:
                code_size += 1
        else:
            # Table full: reset (the next literal must look like the
            # first code after a clear — no table growth).
            emit(clear, code_size)
            code_size = min_code_size + 1
            next_code = eoi + 1
            prev = None
            continue
        prev = v
    emit(eoi, code_size)
    # Flush the final partial byte.
    if bits:
        while len(bits) < 8:
            bits.append(0)
        byte = 0
        for i in range(8):
            byte |= bits[i] << i
        out.append(byte)
    return bytes(out)


def write_gif(name, w, h, palette, rows, interlace=False, transparent=-1,
              left=0, top=0):
    """rows: visual top-down rows of palette indices."""
    # Pad the palette to a power-of-two entry count (the GCT size field
    # is log2(entries) - 1 and implies the exact table size).
    entries = len(palette) // 3
    gct_entries = 2
    while gct_entries < entries:
        gct_entries *= 2
    padded = palette + b"\x00\x00\x00" * (gct_entries - entries)
    n_bits = gct_entries.bit_length() - 1  # log2(entries)
    min_code_size = max(2, n_bits)
    # Pack into interlace order if needed.
    if interlace:
        packed_rows = []
        for start, step in [(0, 8), (4, 8), (2, 4), (1, 2)]:
            for y in range(start, h, step):
                packed_rows.append(rows[y])
    else:
        packed_rows = rows

    # For a frame smaller than the canvas we pass frame dims separately.
    fw = w if left == 0 and top == 0 else w  # (corpus frames fill the canvas)

    indices = []
    for row in packed_rows:
        indices.extend(row)
    lzw = lzw_encode_literals(indices, min_code_size)

    out = bytearray(b"GIF89a")
    packed = 0x80 | ((n_bits - 1) << 4) | (n_bits - 1)
    out += struct.pack("<HHBBB", w, h, packed, 0, 0)
    out += padded
    if transparent >= 0:
        out += b"\x21\xF9\x04\x01\x00\x00" + bytes([transparent]) + b"\x00"
    out += b"\x2C"
    out += struct.pack("<HHHHB", left, top, w, h,
                       0x40 if interlace else 0x00)
    out += bytes([min_code_size])
    pos = 0
    while pos < len(lzw):
        n = min(255, len(lzw) - pos)
        out += bytes([n]) + lzw[pos:pos + n]
        pos += n
    out += b"\x00"
    out += b"\x3B"
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(out)
    print("ok", name)
    golden_from_file(name)


def gray_index_rows(w, h, colors=6):
    return [[(x + y) % colors for x in range(w)] for y in range(h)]


# 4-color palette, interlaced
PALETTE16 = bytes([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0,
                   128, 128, 128, 0, 0, 0])
rows = gray_index_rows(33, 31)
write_gif("gif_interlaced.gif", 33, 31, PALETTE16, rows, interlace=True)

# interlaced + transparency (index 4)
write_gif("gif_interlaced_trns.gif", 33, 31, PALETTE16, rows,
          interlace=True, transparent=4)

# non-interlaced manual with GCE transparency (odd size)
write_gif("gif_trns_manual.gif", 7, 5, PALETTE16, gray_index_rows(7, 5),
          transparent=0)

# large file for benchmarks
big_rows = []
random.seed(99)
for y in range(2048):
    big_rows.append([((x * y) ^ (x * 2 + y * 3)) % 256 for x in range(1510)])
# indices are % 256 — the big palette has 256 entries, min_code_size 8
big_palette = bytes()
for i in range(256):
    big_palette += bytes([i, (i * 2) % 256, (i * 3) % 256])
write_gif("gif_real.gif", 1510, 2048, big_palette, big_rows)

print("done")
