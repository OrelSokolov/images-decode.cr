/* stb_image JPEG decode benchmark — matches tools/bench.cr methodology. */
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
  if (argc < 3) { fprintf(stderr, "usage: stb_bench in.jpg iters\n"); return 2; }
  FILE *f = fopen(argv[1], "rb");
  if (!f) { perror("open"); return 2; }
  fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
  unsigned char *buf = malloc(n);
  if (fread(buf, 1, n, f) != (size_t)n) return 2;
  fclose(f);
  int iters = atoi(argv[2]);

  int w, h, c;
  unsigned char *px = stbi_load_from_memory(buf, n, &w, &h, &c, 4);
  if (!px) { fprintf(stderr, "stbi: %s\n", stbi_failure_reason()); return 1; }
  stbi_image_free(px);

  double t0 = now_ms();
  for (int i = 0; i < iters; i++) {
    px = stbi_load_from_memory(buf, n, &w, &h, &c, 4);
    stbi_image_free(px);
  }
  double dt = now_ms() - t0;
  double mp = (double)w * h / 1e6;
  printf("%-28s %4dx%-4d %6.2f MP  %8.2f ms  %6.1f MP/s\n",
         argv[1], w, h, mp, dt / iters, mp * iters / (dt / 1000.0));
  return 0;
}
