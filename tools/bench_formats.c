/* C reference decode benchmark over the synthetic corpus
 * (bench_data/): stb_image for JPEG/PNG/BMP/GIF, the official qoi.h
 * reference for QOI. Mirrors tools/bench_formats.cr — same output
 * layout, same warmup/auto-iters/best-of-3 methodology — so the two
 * can be diffed or joined by tools/bench_compare.py.
 *
 *   cc -O3 -o bench_formats_c bench_formats.c && ./bench_formats_c
 */
#define STB_IMAGE_IMPLEMENTATION
#include "vendor/stb_image.h"
#define QOI_IMPLEMENTATION
#include "vendor/qoi.h"

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_sec(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + 1e-9 * (double)ts.tv_nsec;
}

static unsigned char *read_file(const char *path, size_t *out_len) {
  FILE *f = fopen(path, "rb");
  if (!f) {
    perror(path);
    exit(2);
  }
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  unsigned char *buf = malloc((size_t)n);
  if (fread(buf, 1, (size_t)n, f) != (size_t)n) {
    fprintf(stderr, "short read: %s\n", path);
    exit(2);
  }
  fclose(f);
  *out_len = (size_t)n;
  return buf;
}

/* Decode with the format's reference decoder; returns RGBA8. */
static unsigned char *decode_any(const char *ext, const unsigned char *data,
                                 size_t len, int *out_w, int *out_h) {
  if (strcmp(ext, "qoi") == 0) {
    qoi_desc desc;
    unsigned char *px = qoi_decode(data, (int)len, &desc, 4);
    if (!px)
      return NULL;
    *out_w = (int)desc.width;
    *out_h = (int)desc.height;
    return px;
  }
  int w, h, c;
  unsigned char *px = stbi_load_from_memory(data, (int)len, &w, &h, &c, 4);
  if (!px)
    return NULL;
  *out_w = w;
  *out_h = h;
  return px;
}

int main(void) {
  const char *dir_path = "bench_data";
  DIR *dir = opendir(dir_path);
  if (!dir) {
    fprintf(stderr, "bench_data/ is empty — run: python3 tools/gen_bench_images.py\n");
    return 1;
  }

  /* Collect and sort the entries so the output matches the Crystal
   * bench (Dir[...].sort). */
  char names[64][64];
  int count = 0;
  struct dirent *ent;
  while ((ent = readdir(dir)) != NULL) {
    const char *e = strrchr(ent->d_name, '.');
    if (!e)
      continue;
    e++;
    if (strcmp(e, "jpg") && strcmp(e, "png") && strcmp(e, "qoi") &&
        strcmp(e, "bmp") && strcmp(e, "gif"))
      continue;
    if (count >= 64) {
      fprintf(stderr, "too many files\n");
      return 2;
    }
    snprintf(names[count], sizeof(names[0]), "%s", ent->d_name);
    count++;
  }
  closedir(dir);
  qsort(names, count, sizeof(names[0]), (int (*)(const void *, const void *))strcmp);

  printf("%-6s %-11s %10s %9s %10s\n", "format", "type", "size", "file", "decode");

  for (int i = 0; i < count; i++) {
    char path[256];
    snprintf(path, sizeof(path), "%s/%s", dir_path, names[i]);
    const char *name = names[i];
    const char *dot = strrchr(name, '.');
    size_t base = (size_t)(dot - name);
    char ext[8], kind[32];
    snprintf(ext, sizeof(ext), "%s", dot + 1);
    snprintf(kind, sizeof(kind), "%.*s", (int)base, name);

    size_t len;
    unsigned char *data = read_file(path, &len);
    int w, h;
    unsigned char *px = decode_any(ext, data, len, &w, &h);
    if (!px) {
      printf("%-6s %-11s DECODE FAILED (%s)\n", ext, kind,
             strcmp(ext, "qoi") == 0 ? "qoi" : "stb");
      free(data);
      continue;
    }
    free(px);
    double mp = (double)w * (double)h / 1e6;
    double file_mb = (double)len / 1e6;

    /* Warmup + iteration calibration (~1.5 s per measurement). */
    double t0 = now_sec();
    px = decode_any(ext, data, len, &w, &h);
    free(px);
    double dt_one = now_sec() - t0;
    int iters = (int)(1.5 / (dt_one + 1e-9));
    if (iters < 3) iters = 3;
    if (iters > 30) iters = 30;

    double best = 1e9;
    for (int rep = 0; rep < 3; rep++) {
      t0 = now_sec();
      for (int k = 0; k < iters; k++) {
        px = decode_any(ext, data, len, &w, &h);
        free(px);
      }
      double dt = (now_sec() - t0) / iters;
      if (dt < best) best = dt;
    }
    free(data);

    printf("%-6s %-11s %4dx%-5d %7.1fMB %7.1f MP/s\n", ext, kind, w, h,
           file_mb, mp / best);
  }
  return 0;
}
