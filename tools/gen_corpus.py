#!/usr/bin/env python3
"""Generate the JPEG conformance corpus for images.cr."""
import os
import sys
from PIL import Image, ImageDraw

OUT = os.path.join(os.path.dirname(__file__), "..", "test_data")
os.makedirs(OUT, exist_ok=True)

def noise(w, h, mode="RGB"):
    import random
    random.seed(42)
    img = Image.new(mode, (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            if mode == "RGB":
                px[x, y] = (random.randrange(256), random.randrange(256), random.randrange(256))
            else:
                px[x, y] = random.randrange(256)
    return img

def gradient(w, h, mode="RGB"):
    img = Image.new(mode, (w, h))
    d = ImageDraw.Draw(img)
    for y in range(h):
        for x in range(w):
            if mode == "RGB":
                d.point((x, y), fill=(x % 256, y % 256, (x + y) % 256))
            else:
                d.point((x, y), fill=(x + y) % 256)
    return img

def save(img, name, **kw):
    path = os.path.join(OUT, name)
    try:
        img.save(path, "JPEG", **kw)
        print("ok", name)
    except Exception as e:
        print("SKIP", name, e)

img = gradient(97, 61)
save(img, "baseline_420.jpg", subsampling=2, quality=90)
save(img, "baseline_422.jpg", subsampling=1, quality=90)
save(img, "baseline_444.jpg", subsampling=0, quality=90)
save(img, "progressive_420.jpg", subsampling=2, quality=85, progressive=True)
save(img, "progressive_444.jpg", subsampling=0, quality=85, progressive=True, optimize=True)
save(gradient(97, 61, "L"), "grayscale.jpg", quality=90)
save(noise(160, 120), "noise_420.jpg", subsampling=2, quality=80)
save(noise(160, 120), "noise_progressive.jpg", subsampling=2, quality=80, progressive=True)
save(gradient(1, 1), "tiny_1x1.jpg", quality=90)
save(gradient(7, 5), "odd_7x5.jpg", subsampling=2, quality=90)
save(gradient(15, 17), "odd_15x17.jpg", subsampling=1, quality=90)
save(gradient(33, 31, "L"), "odd_gray_33x31.jpg", quality=90)
save(gradient(257, 189), "big_420.jpg", subsampling=2, quality=85)
save(gradient(257, 189), "big_progressive.jpg", subsampling=2, quality=85, progressive=True)
# restart markers every 4 MCUs
try:
    save(gradient(97, 61), "restart_420.jpg", subsampling=2, quality=90,
         restart_marker_blocks=4, restart_marker_rows=2)
except Exception as e:
    print("restart params unsupported:", e)
# CMYK (Adobe APP14, inverted ink)
cmyk = gradient(97, 61).convert("CMYK")
save(cmyk, "cmyk.jpg", quality=90)

# real-world progressive photo
src = os.path.expanduser("~/landingpage.jpeg")
if os.path.exists(src):
    with open(src, "rb") as f:
        data = f.read()
    with open(os.path.join(OUT, "real_progressive.jpg"), "wb") as f:
        f.write(data[:len(data)//2])  # truncated variant exercises best-effort
    with open(os.path.join(OUT, "real_full.jpg"), "wb") as f:
        f.write(data)
    print("ok real_progressive.jpg (truncated)")
    print("ok real_full.jpg")
