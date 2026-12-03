# Full-corpus throughput: images.cr vs stb_image side by side.
require "../src/images-decode"

files = Dir["test_data/*.jpg"].sort

files.each do |path|
  data = File.read(path).to_slice
  probe = Images.probe(data).not_nil!
  mp = probe.width * probe.height / 1_000_000.0

  # warmup + timed
  Images.decode(data)
  iters = mp > 1 ? 8 : (mp > 0.1 ? 40 : 200)
  t0 = Time.monotonic
  iters.times { Images.decode(data) }
  dt = (Time.monotonic - t0) / iters

  printf("%-28s %4dx%-4d %6.2f MP  %8.3f ms  %6.1f MP/s\n",
    File.basename(path), probe.width, probe.height, mp,
    dt.total_milliseconds, mp / dt.total_seconds)
end
