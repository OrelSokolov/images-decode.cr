# Benchmark: decode a set of JPEGs N times, report MP/s.
require "../src/images-decode"

files = [
  "test_data/real_full.jpg",    # 1510x2048 progressive 4:2:0 (real photo)
  "test_data/big_420.jpg",      # 257x189 baseline 4:2:0
  "test_data/noise_420.jpg",    # 160x120 high-entropy baseline 4:2:0
]

iters = (ARGV[0]? || "5").to_i

files.each do |path|
  data = File.read(path).to_slice
  probe = Images.probe(data).not_nil!
  mp = probe.width * probe.height / 1_000_000.0

  # warmup
  Images.decode(data)

  t0 = Time.monotonic
  iters.times { Images.decode(data) }
  dt = Time.monotonic - t0

  per = dt / iters
  printf("%-28s %4dx%-4d %6.2f MP  %8.2f ms  %6.1f MP/s\n",
    File.basename(path), probe.width, probe.height, mp,
    per.total_milliseconds, mp / per.total_seconds)
end
