require "../src/images-decode"

# Scaled-decode check: decode with max_w/max_h, print dims, dump RGBA.
path, out_path, max = ARGV
data = File.read(path).to_slice
m = max.to_i32
f = Images.decode(data, m, m).not_nil!
File.open(out_path, "w") do |io|
  io.puts "#{f.width} #{f.height}"
  io.write(f.rgba)
end
puts "scaled: #{f.width}x#{f.height}"
