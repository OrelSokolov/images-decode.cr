#!/usr/bin/env python3
"""Join the C reference and Crystal benchmark outputs into one table
with a Crystal/C ratio. Both benches print rows like:

    bmp    gray_noise  6000x3000     18.0MB  1600.5 MP/s

Usage:
    ./tools/bench_formats_c > /tmp/c.txt
    crystal run tools/bench_formats.cr --release > /tmp/cr.txt
    python3 tools/bench_compare.py /tmp/c.txt /tmp/cr.txt
"""
import re
import sys

ROW = re.compile(
    r"^(\S+)\s+(\S+)\s+(\d+)x(\d+)\s+([\d.]+)MB\s+([\d.]+) MP/s")


def parse(path):
    rows = {}
    with open(path if path != "-" else "/dev/stdin") as f:
        for line in f:
            m = ROW.match(line)
            if not m:
                continue
            fmt, kind = m.group(1), m.group(2)
            rows[(fmt, kind)] = float(m.group(6))
    return rows


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    c = parse(sys.argv[1])
    cr = parse(sys.argv[2])

    keys = sorted(set(c) & set(cr),
                  key=lambda k: (["bmp", "jpg", "png", "qoi", "gif"].index(k[0]), k[1]))
    printf = "%-6s %-11s %10s %10s %7s"

    print(printf % ("format", "type", "C ref", "Crystal", "cr/c"))
    for k in keys:
        ratio = cr[k] / c[k]
        print(printf % (k[0], k[1], f"{c[k]:.0f}", f"{cr[k]:.0f}",
                        f"{ratio:.2f}x"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
