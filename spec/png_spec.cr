require "./spec_helper"

# PNG conformance: every corpus file decodes byte-exact against the
# generated golden (PIL output, or source pixels for the exotic-depth
# files written by tools/gen_png_corpus.py). CORPUS/read/px come from
# spec/jpeg_spec.cr (shared helpers).

def px4(frame, x, y)
  i = (y * frame.width + x) * 4
  {frame.rgba[i], frame.rgba[i + 1], frame.rgba[i + 2], frame.rgba[i + 3]}
end

describe "Images.sniff PNG" do
  it "recognizes PNG" do
    Images.sniff(read("png_rgb8.png")).should eq(:png)
  end
end

describe "Images.probe PNG" do
  it "reads dimensions without decoding" do
    s = Images.probe(read("png_rgb8.png")).not_nil!
    s.width.should eq(97)
    s.height.should eq(61)
    s.format.should eq(:png)
  end
end

describe "Images.decode PNG" do
  it "decodes every corpus file byte-exact against its golden" do
    Dir[File.join(CORPUS, "png_*.png")].sort.each do |path|
      golden_path = "#{path}.golden"
      next unless File.exists?(golden_path)

      frame = Images.decode(File.read(path).to_slice)
      frame.should_not be_nil, path
      frame = frame.not_nil!

      all = File.read(golden_path).to_slice
      nl = all.index(0x0A).not_nil!
      gw, gh = String.new(all[0, nl]).split(" ").map(&.to_i32)
      golden = all[(nl + 1)..]

      frame.width.should eq(gw), path
      frame.height.should eq(gh), path
      frame.rgba.size.should eq(golden.size), path
      frame.rgba.should eq(golden), path
    end
  end

  it "decodes a real interlaced file (libpng output) to the same pixels as non-interlaced" do
    # Corpus interlaced files cover Adam7 via the manual writer; this
    # checks a libpng-produced interlaced stream end-to-end.
    a = Images.decode(read("png_libpng_i.png")).not_nil!
    b = Images.decode(read("png_libpng_n.png")).not_nil!
    a.rgba.should eq(b.rgba)
  end

  it "decodes the large photo without raising" do
    f = Images.decode(read("png_real.png")).not_nil!
    f.width.should eq(1510)
    f.height.should eq(2048)
    f.rgba.size.should eq(1510 * 2048 * 4)
  end

  it "returns nil for corrupt data instead of raising" do
    data = read("png_rgb8.png")
    # Flip a payload byte inside IDAT — CRC catches it.
    corrupt = data.dup
    corrupt[40] = corrupt[40] ^ 0xFF
    Images.decode(corrupt.to_slice).should be_nil

    # Truncated after IHDR: headers parse but there is no image data.
    Images.decode(data[0, 33].to_slice).should be_nil

    # Not a PNG at all.
    Images.decode(Bytes.new(64, 0)).should be_nil
  end

  it "is deterministic (decode twice → identical)" do
    data = read("png_noise_rgb.png")
    a = Images.decode(data).not_nil!
    b = Images.decode(data).not_nil!
    a.rgba.should eq(b.rgba)
  end
end

describe "Images.decode PNG scaled" do
  it "decodes at 1/4 when max dimensions demand it" do
    f = Images.decode(read("png_rgb8.png"), 32, 32).not_nil!
    f.width.should eq(25)   # ceil(97/4)
    f.height.should eq(16)  # ceil(61/4)
    f.rgba.size.should eq(25 * 16 * 4)
  end

  it "does not scale when the image already fits" do
    f = Images.decode(read("png_rgb8.png"), 1000, 1000).not_nil!
    f.width.should eq(97)
    f.height.should eq(61)
  end

  it "box-averages: the gradient's top-left 4x4 block is near-black, bottom-right matches the corner" do
    f = Images.decode(read("png_rgb8.png"), 32, 32).not_nil! # scale 4
    i = 0
    {f.rgba[i], f.rgba[i + 1], f.rgba[i + 2], f.rgba[i + 3]}.should eq({2, 2, 3, 255})
    j = ((f.height - 1) * f.width + f.width - 1) * 4
    # 97x61 at scale 4: the last 4x4 block is clipped to the single
    # corner pixel (96,60).
    {f.rgba[j], f.rgba[j + 1], f.rgba[j + 2], f.rgba[j + 3]}.should eq({96, 60, 156, 255})
  end
end

describe "Images.decode_at_least PNG" do
  it "picks the largest step that still covers the box" do
    f = Images.decode_at_least(read("png_rgb8.png"), 40, 40).not_nil!
    f.width.should eq(97)
    f.height.should eq(61)
  end

  it "scales down as far as the box stays covered" do
    f = Images.decode_at_least(read("png_rgb8.png"), 8, 8).not_nil!
    f.width.should eq(13)
    f.height.should eq(8)
  end
end
