#!/usr/bin/env python3
"""Generate libjpeg-turbo (PIL draft mode) scaled-decode references.

DCT-domain scaling through libjpeg's reduced-size IDCTs — the reference
for images.cr's scaled decode. Dumps raw RGBA with a `W H` header line,
matching tools/dump_scaled.cr output for tools/compare.py.
"""
import os
import sys
from PIL import Image

corpus = sys.argv[1] if len(sys.argv) > 1 else "test_data"
outdir = sys.argv[2] if len(sys.argv) > 2 else "/tmp/scaled_ref"
os.makedirs(outdir, exist_ok=True)

def target_for(w, h, s):
    # (w//t, h//t) both in [s, 2s) so PIL draft picks exactly s.
    return (max(1, w // s), max(1, h // s))

for name in sorted(os.listdir(corpus)):
    if not name.endswith(".jpg"):
        continue
    path = os.path.join(corpus, name)
    for s in (2, 4, 8):
        im = Image.open(path)
        # draft() forces libjpeg's scaled DCT decode.
        im.draft("RGB", target_for(*im.size, s))
        if not (im.decoderconfig and im.decoderconfig[0] == s):
            # Too small for PIL to express this scale (its rule needs
            # both dimensions >= s * target); skip the reference.
            print(f"{name:28s} 1/{s} -> skipped (draft picked "
                  f"{im.decoderconfig and im.decoderconfig[0]})")
            continue
        im.load()
        rgb = im.convert("RGBA")
        stem = name.replace(".jpg", "")
        out = os.path.join(outdir, f"{stem}_s{s}.raw")
        with open(out, "wb") as f:
            f.write(f"{rgb.width} {rgb.height}\n".encode())
            f.write(rgb.tobytes())
        print(f"{name:28s} 1/{s} -> {rgb.width}x{rgb.height}")
