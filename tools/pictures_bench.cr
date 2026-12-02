# Per-file JPEG decode benchmark (images.cr, Crystal) for the Pictures
# corpus: full-resolution RGBA decode AND scaled thumbnail decode
# (DCT-domain, bounded by the target box). Prints TSV to stdout:
#   path \t width \t height \t full_ms \t scaled_ms \t out_w \t out_h
# The first decode of each file is the warmup (plane-arena pooling),
# then each mode is timed over `iters` runs. GC.collect separates the
# two timings so each carries its own allocation cost. Progress dots
# on stderr.
#
# Requires the JPEG module directly (not src/images, which also pulls
# the codecs still in development): this benchmark must build no
# matter their state. Frame/DecodeError are duplicated here for the
# same reason — they live in src/images.cr.

module Images
  class DecodeError < Exception
  end

  record Frame, width : Int32, height : Int32, rgba : Bytes
end

require "../src/jpeg/jpeg"

iters = ARGV[0].to_i
target = ARGV[1].to_i

ARGV[2..].each do |path|
  begin
    data = File.read(path).to_slice
  rescue
    printf("%s\tERR\tread\n", path)
    STDOUT.flush
    next
  end

  full = Images::JPEG.decode(data)
  scaled = Images::JPEG.decode(data, target, target)
  if full.nil? || scaled.nil?
    printf("%s\tERR\tdecode\n", path)
    STDOUT.flush
    STDERR << 'x'
    next
  end

  GC.collect
  t0 = Time.instant
  iters.times { Images::JPEG.decode(data) }
  full_ms = (Time.instant - t0).total_milliseconds / iters

  GC.collect
  t0 = Time.instant
  iters.times { Images::JPEG.decode(data, target, target) }
  scaled_ms = (Time.instant - t0).total_milliseconds / iters

  printf("%s\t%d\t%d\t%.3f\t%.3f\t%d\t%d\n", path, full.width, full.height,
    full_ms, scaled_ms, scaled.width, scaled.height)
  STDOUT.flush
  STDERR << '.'
end
STDERR << '\n'
