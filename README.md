# images-decode.cr

Pure Crystal image decoding, zero C dependencies — the whole pipeline
compiles with the Crystal compiler alone, which keeps Android/iOS
cross-compilation trivial. Decode-only by design: `Images.decode`
returns an RGBA8 frame for every supported format, with scaled
thumbnail decoding on the same call.

## Supported formats

| format | variants | scaled decode |
|---|---|---|
| JPEG | baseline + progressive, grayscale / YCbCr / RGB / Adobe CMYK / YCCK, 4:4:4 / 4:2:2 / 4:2:0 (odd ratios), restart markers, MJPEG | 1/2, 1/4, 1/8 (component-space box average) |
| PNG | bit depths 1–16, gray / palette / RGB / gray+alpha / RGBA, tRNS, Adam7 interlace | 1/2, 1/4, 1/8 (RGBA box average) |
| QOI | RGB / RGBA | 1/2, 1/4, 1/8 |
| BMP | CORE / INFO / V4 / V5 headers, 1/4/8-bit palettes, 16 (5-5-5 + bitfields) / 24 / 32 bpp, RLE4 / RLE8, top-down | 1/2, 1/4, 1/8 |
| GIF | LZW, global/local palettes, transparency, interlace — first frame of animations | 1/2, 1/4, 1/8 |

Corrupt or truncated input returns `nil` (or a best-effort frame for
JPEG); the decoders never raise on image data.

## JPEG

A faithful scalar port of [zune-jpeg](https://github.com/etemesi254/zune-jpeg)
(Rust; MIT / Apache-2.0 / Zlib), one of the fastest pure-Rust JPEG
decoders (itself derived from stb_image's integer IDCT and
libjpeg-turbo's fancy upsampling). The Rust reference lives in
`reference/zune-jpeg` (0.4.13); color conversion uses the precise
Bt.601 14-bit constants introduced in zune-jpeg 0.4.21.

Pipeline: marker parser → Huffman bitstream (9-bit lookahead + fast-AC
tables, marker-aware refills) → dequantize/dezigzag → integer IDCT →
triangle-filter upsampling (4:2:0/4:2:2) → color conversion.

### Conformance

- **Byte-exact vs zune-jpeg 0.4.13** on the whole synthetic corpus
  (baseline/progressive/grayscale/noise/subsampling variants/odd sizes).
- **CMYK**: this port matches libjpeg-turbo (PIL) exactly; zune 0.4.21's
  CMYK→RGBA path writes 3-byte chunks into 4-channel output and is wrong
  there.
- One real-world 3 Mpx progressive photo differs from the Rust references
  by ±1 on ~0.5% of pixels — the two zune versions themselves disagree on
  that file by ±3 across the whole frame, so this is IDCT rounding noise,
  not a decode error.
- Truncated images decode best-effort (never raise) or return `nil`.

## PNG

A clean-room decoder built around a hand-written inflate:

- **DEFLATE** (RFC 1951) with the Wuffs-style tricks: 64-bit bit
  accumulator refilled with 32-bit little-endian loads, canonical
  Huffman decoding through flat 10-bit fast tables, LZ77 copies in
  8-byte chunks, and *all-at-once* decompression into one buffer so
  the fast inner loop runs unimpeded by per-row bounds.
- **Checksums**: CRC-32 with slicing-by-8 tables and Adler-32 with a
  deferred-modulo 16-byte unroll — both verified by default.
- **Unfiltering** (types 0–4) in place on raw pointers; Adam7 passes
  expand through a scattered-pixel path.
- 16-bit channels are reduced with `>>8` (png_set_strip_16 semantics).

zlib (the format) inflates at ~400 MB/s scalar here — ~2× slower than
zlib-the-library's SIMD paths, but well ahead of byte-at-a-time
implementations. Scaled decode box-averages the frame: PNG's DEFLATE
stage cannot be skipped, so unlike JPEG there is no entropy-stage
saving — the win is output memory and color-conversion cost.

## QOI

A direct decoder loop over the index/diff/luma/run/RGB/RGBA opcodes
(spec v1). Runs fill 4 bytes at a time through a broadcast u32.

## BMP

CORE/INFO/V4/V5 headers, bottom-up and top-down rows, 1/4/8-bit
palettes (the reserved palette byte is not alpha), 16 bpp 5-5-5 and
BI_BITFIELDS masks with bit-replication channel scaling, 32 bpp with
optional alpha masks, and RLE4/RLE8 (encoded runs, absolute runs,
deltas).

## GIF

First-frame decode to RGBA8: LZW with 3–11 bit code sizes (clear/EOI,
KwKwK), global/local palettes, Graphic-Control transparency (the
palette color is kept with alpha 0, PIL semantics), 4-pass row
interlacing. The frame is composited onto a transparent canvas of the
logical screen size.

## API

```crystal
require "images-decode"

# Full decode to straight-alpha RGBA8:
frame = Images.decode(File.read("photo.jpg").to_slice)
frame.width   # Int32
frame.height  # Int32
frame.rgba    # Bytes, width * height * 4

# Thumbnail: may return a 1/2, 1/4 or 1/8 box-averaged frame:
frame = Images.decode(bytes, max_w, max_h)

# Scaled decode bounded below — the frame covers min_w×min_h:
frame = Images.decode_at_least(bytes, min_w, min_h)

# Header-only probe:
size = Images.probe(bytes)   # => Images::Size(width, height, format)

# Format sniffing (pure magic bytes):
Images.sniff(bytes)          # => :jpeg, :png, :qoi, :gif, :bmp, :webp...
```

`Images.decode` returns `nil` for undecodable input — never raises for
corrupt image data.

## Performance

Release-mode scalar decode on Apple Silicon (M-series, 2026);
`crystal build --release` (see the JPEG table below for the stb_image
comparison). Corpus numbers are best-of-3 (`tools/bench_corpus.cr`,
`tools/bench_formats.cr`; warm runs). The JPEG decoder was measured on
the committed tree; in-progress work in the working tree may shift it.

Reference photo (1510×2048, ~3.1 MP) per codec:

| codec | file | throughput |
|---|---|---:|
| BMP (24 bpp) | bmp_real.bmp | ~4800 MP/s |
| QOI | qoi_real.qoi | ~675 MP/s |
| JPEG (progressive 4:2:0) | real_full.jpg | ~327 MP/s |
| GIF (LZW, literal-heavy) | gif_real.gif | ~233 MP/s |
| PNG (RGB8, zlib) | png_real.png | ~101 MP/s |

For scale: image-rs measured libpng at ~208 MP/s and stb_image at ~228
MP/s on an Apple M4 (2026); those use SIMD-accelerated inflate — this
PNG decoder is scalar-only, so ~101 MP/s end-to-end (inflate ~400 MB/s
plus filtering) is within the expected scalar envelope.

Full JPEG corpus (MP/s, ours ÷ stb in the last column):

| file | size | images.cr | stb_image | ratio |
|---|---|---:|---:|---:|
| real_full.jpg (progressive 4:2:0) | 1510×2048 | 316 | 189 | 1.67× |
| real_progressive.jpg | 1510×2048 | 628 | 479 | 1.31× |
| big_420.jpg (baseline 4:2:0) | 257×189 | 441 | 367 | 1.20× |
| big_progressive.jpg | 257×189 | 233 | 225 | 1.04× |
| restart_420.jpg | 97×61 | 361 | 295 | 1.22× |
| baseline_420.jpg | 97×61 | 298 | 299 | 1.00× |
| baseline_422.jpg | 97×61 | 280 | 270 | 1.04× |
| baseline_444.jpg | 97×61 | 237 | 229 | 1.04× |
| cmyk.jpg | 97×61 | 248 | 216 | 1.15× |
| grayscale.jpg | 97×61 | 442 | 570 | 0.78× |
| odd_gray_33x31.jpg | 33×31 | 240 | 292 | 0.82× |
| progressive_420.jpg | 97×61 | 186 | 186 | 1.00× |
| progressive_444.jpg | 97×61 | 130 | 128 | 1.02× |
| noise_420.jpg | 160×120 | 167 | 139 | 1.20× |
| noise_422.jpg | 160×120 | 140 | 111 | 1.26× |
| noise_444.jpg | 160×120 | 96 | 73 | 1.32× |
| noise_progressive.jpg | 160×120 | 86 | 68 | 1.27× |
| odd_15x17.jpg | 15×17 | 61 | 56 | 1.09× |
| odd_7x5.jpg | 7×5 | 15 | 9 | 1.67× |

At parity or faster on 17 of 20 files (up to 1.7× on real photos);
the worst case is tiny grayscale images at ~1.3× slower, well within
the usual 1.5× ceiling for managed-vs-C scalar code. Crystal has no
stable SIMD API, so the NEON gap is structural.

**Always build with `--release`** (`crystal build --release`,
`crystal spec --release`). Without it the optimizer is off and the
decoders run 10–30× slower — this is the most common reason for a
"10× slower than C" measurement.

Implementation notes for the hot paths (all byte-exact against the
zune-jpeg port):

- row kernels (color convert, upsampling, IDCT output) run on raw
  pointers with no bounds checks and no per-row allocations;
- one pooled scratch arena backs all component planes per decode, and
  the progressive coefficient store is a single pooled allocation;
- derived Huffman tables live in flat buffers (2–3 allocations per
  table) and are cached process-wide keyed by the raw DHT payload —
  standard Annex-K tables are built once per process and shared;
- the decoder tracks whether a block has non-zero AC coefficients
  during entropy decode, so flat blocks skip the full IDCT.

## Scaled decode (thumbnails)

`Images.decode(bytes, max_w, max_h)` may return a 1/2, 1/4 or 1/8
frame: for JPEG, s×s samples are box-averaged in component space
(before color conversion), so output memory and color-conversion cost
drop by s². Entropy decoding and the IDCT still run at full
resolution — the output matches a box-average of the full decode
(mean error ≈ 0.04). True scaled-IDCT kernels (libjpeg-style, skipping
high frequencies) are future work. PNG/QOI/BMP/GIF average the RGBA
frame instead — only PNG's inflate cost is irreducible (see the PNG
section).

`Images.decode_at_least(bytes, min_w, min_h)` picks the largest step
whose output still covers a display box, for callers that must never
upscale a texture.

## Conformance harness

`tools/` holds the conformance harness: `gen_corpus.py` (PIL-generated
JPEG corpus), `gen_png_corpus.py` / `gen_qoi_corpus.py` /
`gen_bmp_corpus.py` / `gen_gif_corpus.py` (per-format corpora with
goldens; the PNG/BMP/GIF generators also hand-roll encoders for
exotic variants PIL cannot save — interlace, RLE, forced filters,
16-bit color), `ref_decode.c` (stb_image reference), `compare.py`,
and a Rust zune-jpeg dumper. `crystal spec` runs the golden-value
specs (50 examples across the five codecs).

## Status

- [x] JPEG decode (baseline, progressive, CMYK/YCCK, restart markers)
- [x] PNG decode (bit depths 1–16, interlace, tRNS)
- [x] QOI decode
- [x] BMP decode (RLE4/RLE8, bitfields, top-down)
- [x] GIF decode (first frame, LZW, interlace, transparency)
- [x] Conformance harness + specs for all codecs
- [x] Scaled decode (1/2, 1/4, 1/8) for thumbnails, all codecs
- [ ] JPEG DCT-domain scaled decode (libjpeg jidctred kernels)
- [ ] GIF animation (frame sequences beyond the first frame)
- [ ] APNG
- [ ] WebP/HEIC: sniff-only (pure ports of VP8/AV1 are out of scope;
      optional bindings may come later)

## License

MIT. The JPEG decoder is a port of zune-jpeg (MIT / Apache-2.0 / Zlib);
see `reference/zune-jpeg` for the original sources and licenses. The
PNG, QOI, BMP and GIF decoders are original Crystal implementations
written against the public format specifications.
