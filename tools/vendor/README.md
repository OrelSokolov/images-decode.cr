Vendored single-file C reference decoders for the benchmarks:

- `stb_image.h` — v2.34, public domain (nothings.org/stb). JPEG, PNG,
  BMP and GIF decoding for `tools/bench_formats.c` and the JPEG
  stb comparison in the README.
- `qoi.h` — MIT, Dominic Szablewski (phoboslab.org). The official QOI
  reference decoder.

Both are used through `#define STB_IMAGE_IMPLEMENTATION` /
`#define QOI_IMPLEMENTATION` in the including .c file.
