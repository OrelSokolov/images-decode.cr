# Benchmark: scaled decode of a real photo (thumbnail path).
require "../src/images-decode"

data = File.read("test_data/real_full.jpg").to_slice
probe = Images.probe(data).not_nil!
mp = probe.width * probe.height / 1_000_000.0

cases = { {nil, 1}, {512, 4}, {256, 8} }
cases.each do |max, s|
  Images.decode(data, max, max) # warmup
  t0 = Time.monotonic
  5.times { Images.decode(data, max, max) }
  per = (Time.monotonic - t0) / 5
  f = Images.decode(data, max, max).not_nil!
  printf("scale 1/%d → %dx%-4d %8.2f ms  %6.1f MP/s (source)\n",
    s, f.width, f.height, per.total_milliseconds, mp / per.total_seconds)
end
