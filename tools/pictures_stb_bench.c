/* Per-file JPEG decode benchmark (stb_image, C) for the Pictures
 * corpus: full-resolution RGBA decode, the only mode stb offers.
 * Prints TSV to stdout: path \t width \t height \t ms_per_decode
 * (one warmup decode, then the timed loop). Progress dots on stderr.
 */
#define STB_IMAGE_IMPLEMENTATION
#include "../../egui.cr/vendor/stb_image.h"
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static double now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: pictures_stb_bench iters in.jpg...\n");
    return 2;
  }
  int iters = atoi(argv[1]);

  for (int a = 2; a < argc; a++) {
    const char *path = argv[a];
    FILE *f = fopen(path, "rb");
    if (!f) {
      printf("%s\tERR\topen\n", path);
      fflush(stdout);
      continue;
    }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char *buf = malloc(n);
    if (fread(buf, 1, n, f) != (size_t)n) {
      printf("%s\tERR\tread\n", path);
      fflush(stdout);
      fclose(f);
      continue;
    }
    fclose(f);

    int w, h, c;
    unsigned char *px = stbi_load_from_memory(buf, n, &w, &h, &c, 4);
    if (!px) {
      printf("%s\tERR\tstbi\n", path);
      fflush(stdout);
      fputc('x', stderr);
      free(buf);
      continue;
    }
    stbi_image_free(px);

    double t0 = now_ms();
    for (int i = 0; i < iters; i++) {
      px = stbi_load_from_memory(buf, n, &w, &h, &c, 4);
      stbi_image_free(px);
    }
    double ms = (now_ms() - t0) / iters;
    printf("%s\t%d\t%d\t%.3f\n", path, w, h, ms);
    fflush(stdout);
    fputc('.', stderr);
    free(buf);
  }
  fputc('\n', stderr);
  return 0;
}
