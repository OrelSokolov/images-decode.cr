#!/usr/bin/env python3
"""Generate the synthetic benchmark corpus (bench_data/): 6000x3000
images of three content types, each in the five decoded formats.

Content types:
  gray_noise  — uniform random grayscale (incompressible)
  rgb_noise   — uniform random RGB (incompressible)
  checker     — 2x2 checkerboard of huge cells (flat, maximally
                compressible)

Formats: JPEG (baseline), PNG, QOI, BMP, GIF. JPEG/PNG/BMP/GIF are
written by PIL; QOI is encoded by tools/qoi_encode.cr from the PNG
via this library's own decoder (subprocess).

One-time generation (~a minute, mostly GIF quantization + QOI run):
  python3 tools/gen_bench_images.py
"""
import os
import struct
import subprocess
import sys

from PIL import Image

ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT = os.path.join(ROOT, "bench_data")
os.makedirs(OUT, exist_ok=True)

W, H = 6000, 3000
TYPES = ("gray_noise", "rgb_noise", "checker")


def make_image(kind):
    if kind == "gray_noise":
        # os.urandom is the fast path for 18 MB of noise.
        return Image.frombytes("L", (W, H), os.urandom(W * H))
    if kind == "rgb_noise":
        return Image.frombytes("RGB", (W, H), os.urandom(W * H * 3))
    if kind == "checker":
        small = Image.new("L", (2, 2))
        px = small.load()
        px[0, 0] = 0; px[1, 0] = 255
        px[0, 1] = 255; px[1, 1] = 0
        return small.resize((W, H), Image.NEAREST)
    raise ValueError(kind)


def save(img, kind, fmt):
    name = f"{kind}.{fmt}"
    path = os.path.join(OUT, name)
    if fmt == "jpg":
        img.save(path, "JPEG", quality=90)
    elif fmt == "png":
        img.save(path, "PNG")
    elif fmt == "bmp":
        img.save(path, "BMP")
    elif fmt == "gif":
        if img.mode == "RGB":
            img = img.quantize(colors=256)
        img.save(path, "GIF")
    else:
        raise ValueError(fmt)
    print(f"ok {name} {os.path.getsize(path) // 1024} KiB")


for kind in TYPES:
    img = make_image(kind)
    for fmt in ("jpg", "png", "bmp", "gif"):
        save(img, kind, fmt)
    # QOI: encoded from the PNG by the Crystal tool.
    png = os.path.join(OUT, f"{kind}.png")
    qoi = os.path.join(OUT, f"{kind}.qoi")
    subprocess.run(
        ["crystal", "run", "tools/qoi_encode.cr", "--release", "--", png, qoi],
        cwd=ROOT, check=True,
    )

print("done:", ", ".join(sorted(os.listdir(OUT))))
