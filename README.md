# images.cr

Pure Crystal image decoding. Zero C dependencies — the whole pipeline
compiles with the Crystal compiler alone, which keeps Android/iOS
cross-compilation trivial.

## JPEG

A faithful scalar port of [zune-jpeg](https://github.com/etemesi254/zune-jpeg)
(Rust; MIT / Apache-2.0 / Zlib), one of the fastest pure-Rust JPEG decoders
(itself derived from stb_image's integer IDCT and libjpeg-turbo's fancy
upsampling). The Rust reference lives in `reference/zune-jpeg` (0.4.13);
color conversion uses the precise Bt.601 14-bit constants introduced in
zune-jpeg 0.4.21.

Pipeline: marker parser → Huffman bitstream (9-bit lookahead + fast-AC
tables, marker-aware refills) → dequantize/dezigzag → integer IDCT →
triangle-filter upsampling (4:2:0/4:2:2) → color conversion.

Supported: baseline + progressive, 8-bit, grayscale / YCbCr / RGB / Adobe
CMYK / YCCK, 4:4:4 / 4:2:2 / 4:2:0 (and odd ratios), restart markers,
MJPEG (missing-DHT injection), best-effort decoding of corrupt files.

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

`tools/` holds the conformance harness: `gen_corpus.py` (PIL-generated
corpus), `ref_decode.c` (stb_image reference), `compare.py`, and a Rust
zune-jpeg dumper. `crystal spec` runs the golden-value specs.

## API

```crystal
require "images"

# Full decode to straight-alpha RGBA8:
frame = Images.decode(File.read("photo.jpg").to_slice)
frame.width   # Int32
frame.height  # Int32
frame.rgba    # Bytes, width * height * 4

# Header-only probe:
size = Images.probe(bytes)   # => Images::Size(width, height, format)

# Format sniffing (pure magic bytes):
Images.sniff(bytes)          # => :jpeg, :png, :gif, :bmp, :webp...
```

`Images.decode` returns `nil` for undecodable input — never raises for
corrupt image data.

## Performance

Release-mode scalar decode, Apple Silicon (reference: 1510×2048 progressive
4:2:0 photo, ~3.1 MP):

| decoder | throughput |
|---|---|
| zune-jpeg 0.4.13 (Rust + NEON) | 417 MP/s |
| stb_image (C, scalar) | 182 MP/s |
| **images.cr (Crystal, scalar)** | **~155 MP/s** |

Crystal has no stable SIMD API, so the NEON gap is structural; against
scalar C the port sits within ~1.2×.

## Scaled decode (thumbnails)

`Images.decode(bytes, max_w, max_h)` may return a 1/2, 1/4 or 1/8 frame:
s×s samples are box-averaged in component space (before color
conversion), so output memory and color-conversion cost drop by s².
Entropy decoding and the IDCT still run at full resolution — the output
matches a box-average of the full decode (mean error ≈ 0.04). True
scaled-IDCT kernels (libjpeg-style, skipping high frequencies) are
future work.

## Status

- [x] JPEG decode (baseline, progressive, CMYK/YCCK, restart markers)
- [x] Conformance harness + specs
- [x] Scaled decode (1/2, 1/4, 1/8) for thumbnails
- [ ] PNG (zune-png port) and BMP/GIF/QOI codecs
- [ ] WebP/HEIC: sniff-only (pure ports of VP8/AV1 are out of scope;
      optional bindings may come later)

## License

MIT. The JPEG decoder is a port of zune-jpeg (MIT / Apache-2.0 / Zlib);
see `reference/zune-jpeg` for the original sources and licenses.
