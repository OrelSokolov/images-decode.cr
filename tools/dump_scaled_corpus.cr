# Scaled-decode conformance: dump RGBA for every corpus file at every
# forced scale (decoder.scale set directly), for diffing against the
# PIL/libjpeg references from tools/gen_scaled_ref.py.
require "../src/images-decode"

corpus = ARGV[0]? || "test_data"
outdir = ARGV[1]? || "/tmp/scaled_ours"

Dir.mkdir_p(outdir)

Dir[File.join(corpus, "*.jpg")].sort.each do |path|
  name = File.basename(path, ".jpg")
  data = File.read(path).to_slice
  {2, 4, 8}.each do |s|
    out_path = File.join(outdir, "#{name}_s#{s}.raw")
    begin
      dec = Images::JPEG::JpegDecoder.new(data)
      dec.decode_headers
      dec.scale = s
      rgba = dec.decode
      f = Images::Frame.new(width: dec.width_out, height: dec.height_out, rgba: rgba)
      File.open(out_path, "w") do |io|
        io.puts "#{f.width} #{f.height}"
        io.write(f.rgba)
      end
      printf("%-28s 1/%d -> %dx%d\n", File.basename(path), s, f.width, f.height)
    rescue ex : Images::DecodeError
      printf("%-28s 1/%d -> ERROR %s\n", File.basename(path), s, ex.message)
    end
  end
end
