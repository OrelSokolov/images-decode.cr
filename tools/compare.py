#!/usr/bin/env python3
"""Compare two raw RGBA dumps (dims header + pixel data)."""
import sys

def load(path):
    with open(path, "rb") as f:
        dims = f.readline().split()
        w, h = int(dims[0]), int(dims[1])
        data = f.read()
    assert len(data) == w * h * 4, f"{path}: expected {w*h*4}, got {len(data)}"
    return w, h, data

wa, ha, a = load(sys.argv[1])
wb, hb, b = load(sys.argv[2])

if (wa, ha) != (wb, hb):
    print(f"FAIL dims: ours {wa}x{ha} vs ref {wb}x{hb}")
    sys.exit(1)

max_diff = 0
total = 0
mismatch = 0
for i in range(0, len(a), 4):
    for c in range(3):  # compare RGB, alpha both 255
        d = abs(a[i + c] - b[i + c])
        if d > 0:
            mismatch += 1
        total += d
        if d > max_diff:
            max_diff = d

mean = total / (len(a) // 4 * 3)
status = "OK " if max_diff <= 2 and mean < 0.2 else "WARN" if max_diff <= 6 else "FAIL"
print(f"{status} {sys.argv[2].split('/')[-1]:28s} max={max_diff} mean={mean:.3f} mismatch_px={mismatch}")
sys.exit(0 if status == "OK " else (1 if status == "FAIL" else 0))
