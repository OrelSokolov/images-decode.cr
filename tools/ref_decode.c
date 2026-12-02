/* Reference JPEG decoder (stb_image) for conformance checks. */
#define STB_IMAGE_IMPLEMENTATION
#include "../../egui.cr/vendor/stb_image.h"
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
  if (argc < 3) { fprintf(stderr, "usage: ref_decode in.jpg out.bin\n"); return 2; }
  FILE *f = fopen(argv[1], "rb");
  if (!f) { perror("open"); return 2; }
  fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
  unsigned char *buf = malloc(n);
  if (fread(buf, 1, n, f) != (size_t)n) return 2;
  fclose(f);
  int w, h, c;
  unsigned char *px = stbi_load_from_memory(buf, n, &w, &h, &c, 4);
  if (!px) { fprintf(stderr, "stbi: %s\n", stbi_failure_reason()); return 1; }
  FILE *o = fopen(argv[2], "wb");
  if (!o) { perror("out"); return 2; }
  fprintf(o, "%d %d\n", w, h);
  fwrite(px, 1, (size_t)w * h * 4, o);
  fclose(o);
  stbi_image_free(px);
  return 0;
}
