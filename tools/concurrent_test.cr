# Concurrent scaled-decode test — reproduces the egui.cr folder_gallery
# worker pool (Fiber::ExecutionContext::Isolated threads pulling off a
# shared queue) against the same sequential decode the pictures_bench
# measures, on the same files. Optional knobs replicate the app's GC
# environment:
#
#   crystal build --release -o build/concurrent_test tools/concurrent_test.cr
#   ./build/concurrent_test <workers> [heap_mb] [churn_mb_per_s] <file...>
#
#   heap_mb  — live heap held while decoding (app: textures + fonts + UI)
#   churn_mb — background allocation rate (app: immediate-mode frames)
#
# Prints per-file decode ms for sequential and for the pool, plus pool
# wall time. Reads files into memory first so IO is out of the picture;
# one warmup decode per file (plane-arena pooling) before each phase.

require "../src/images-decode"

workers = ARGV[0].to_i
heap_mb = ARGV[1]?.try(&.to_i) || 0
churn = ARGV[2]?.try(&.to_f) || 0.0
files = ARGV[3..]
raise "usage: concurrent_test <workers> <heap_mb> <churn_mb_s> <file...>" if workers < 1 || files.empty?

data = files.map { |f| File.read(f).to_slice }

# Live heap: random-sized Bytes kept for the run, like the app's
# textures/fonts/UI state the GC must mark on every cycle.
live = [] of Bytes
if heap_mb > 0
  left = heap_mb * 1024 * 1024
  while left > 0
    n = {Random.rand(16 * 1024)..(2 * 1024 * 1024).to_i32}.sample.min? || left
    n = {n, left}.min
    live << Bytes.new(n)
    left -= n
  end
  GC.collect
  printf("live heap: %dMB\n", heap_mb)
end

# Churn thread: allocates at churn MB/s (the immediate-mode frame loop).
stop = false
if churn > 0
  Fiber::ExecutionContext::Isolated.new("churn") do
    slice = (churn * 1024 * 1024 / 20).to_i.clamp(1..)
    until stop
      Bytes.new(slice) # allocated then dropped — pure GC pressure
      sleep 50.milliseconds
    end
  end
end

data.each { |d| Images::JPEG.decode(d, 256, 256) } # warmup

GC.collect
puts "— sequential (1 thread)"
data.each_with_index do |d, i|
  t0 = Time.instant
  Images::JPEG.decode(d, 256, 256)
  printf("  %s\t%.1fms\n", File.basename(files[i]),
    (Time.instant - t0).total_milliseconds)
end

GC.collect
puts "— pool (#{workers} Isolated threads)"
jobs = Channel(Int32).new(files.size)
files.size.times { |i| jobs.send(i) }
jobs.close

results = Channel({Int32, Float64}).new(files.size)
workers.times do |w|
  Fiber::ExecutionContext::Isolated.new("ct-#{w}") do
    while (i = jobs.receive?)
      t0 = Time.instant
      Images::JPEG.decode(data[i], 256, 256)
      results.send({i, (Time.instant - t0).total_milliseconds})
    end
  end
end

wall0 = Time.instant
files.size.times do
  i, ms = results.receive
  printf("  %s\t%.1fms\n", File.basename(files[i]), ms)
end
printf("  wall: %.1fms (%d files, %d workers)\n",
  (Time.instant - wall0).total_milliseconds, files.size, workers)
stop = true
