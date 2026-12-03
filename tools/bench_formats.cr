# Multi-codec throughput benchmark (best-of-3, release builds).
require "../src/images-decode"

files = {
  "jpeg" => "real_full.jpg",
  "png"  => "png_real.png",
  "qoi"  => "qoi_real.qoi",
  "bmp"  => "bmp_real.bmp",
  "gif"  => "gif_real.gif",
}

files.each do |codec, name|
  data = File.read("test_data/#{name}").to_slice
  probe = Images.probe(data).not_nil!
  mp = probe.width * probe.height / 1_000_000.0
  Images.decode(data)
  iters = 6
  best = Float64::MAX
  3.times do
    t0 = Time.monotonic
    iters.times { Images.decode(data) }
    dt = (Time.monotonic - t0).total_seconds / iters
    best = dt if dt < best
  end
  printf("%-5s %-16s %4dx%-4d %7.1f MP/s\n", codec, name, probe.width,
    probe.height, mp / best)
end
