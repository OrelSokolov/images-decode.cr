#!/usr/bin/env crystal
# Dump the images.cr decode of a JPEG as raw RGBA for conformance checks.
# Usage: dump.cr in.jpg out.bin

require "../src/images-decode"

abort "usage: dump.cr in.jpg out.bin" unless ARGV.size == 2

bytes = File.read(ARGV[0]).to_slice
frame = Images.decode(bytes)
abort "decode failed: #{ARGV[0]}" unless frame

File.open(ARGV[1], "w") do |io|
  io.puts "#{frame.width} #{frame.height}"
  io.write(frame.rgba)
end
