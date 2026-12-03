# Probe: bare Images::JPEG.decode_at_least — the exact entry an app
# like egui.cr's ImageLoader calls. No GUI, no pool: one warmup decode
# per file, then a timed one.
require "../src/images-decode"

ARGV.each do |f|
  data = File.read(f).to_slice
  Images::JPEG.decode_at_least(data, 256, 256) # warmup
  t0 = Time.instant
  fr = Images::JPEG.decode_at_least(data, 256, 256)
  printf("%s\t%.1fms\t%dx%d\n", File.basename(f),
    (Time.instant - t0).total_milliseconds, fr.try(&.width) || 0,
    fr.try(&.height) || 0)
end
