require "./spec_helper"

# BMP conformance: corpus files decode byte-exact against goldens
# (PIL output for standard variants; source pixels for the manual
# RLE/top-down/16bpp/bitfields files written by tools/gen_bmp_corpus.py).

describe "Images.sniff BMP" do
  it "recognizes BMP" do
    Images.sniff(read("bmp_rgb24.bmp")).should eq(:bmp)
  end
end

describe "Images.probe BMP" do
  it "reads dimensions without decoding" do
    s = Images.probe(read("bmp_rgb24.bmp")).not_nil!
    s.width.should eq(97)
    s.height.should eq(61)
    s.format.should eq(:bmp)
  end

  it "handles top-down (negative height) headers" do
    s = Images.probe(read("bmp_topdown24.bmp")).not_nil!
    s.width.should eq(33)
    s.height.should eq(31)
  end
end

describe "Images.decode BMP" do
  it "decodes every corpus file byte-exact against its golden" do
    Dir[File.join(CORPUS, "bmp_*.bmp")].sort.each do |path|
      next unless File.exists?("#{path}.golden") # bmp_real: bench-only file
      frame = Images.decode(File.read(path).to_slice)
      frame.should_not be_nil, path
      frame = frame.not_nil!

      all = File.read("#{path}.golden").to_slice
      nl = all.index(0x0A).not_nil!
      gw, gh = String.new(all[0, nl]).split(" ").map(&.to_i32)
      golden = all[(nl + 1)..]

      frame.width.should eq(gw), path
      frame.height.should eq(gh), path
      frame.rgba.should eq(golden), path
    end
  end

  it "decodes the large file without raising" do
    f = Images.decode(read("bmp_real.bmp")).not_nil!
    f.width.should eq(1510)
    f.height.should eq(2048)
    f.rgba.size.should eq(1510 * 2048 * 4)
  end

  it "returns nil for corrupt data instead of raising" do
    data = read("bmp_rgb24.bmp")
    # Truncate mid-pixel-data.
    Images.decode(data[0, data.size // 2].to_slice).should be_nil
    # Corrupt the magic.
    corrupt = data.dup
    corrupt[0] = 'X'.ord.to_u8
    Images.decode(corrupt.to_slice).should be_nil
    # Unsupported compression.
    corrupt = data.dup
    corrupt[30] = 5_u8
    Images.decode(corrupt.to_slice).should be_nil
  end
end

describe "Images.decode BMP scaled" do
  it "decodes at 1/4 when max dimensions demand it" do
    f = Images.decode(read("bmp_rgb24.bmp"), 32, 32).not_nil!
    f.width.should eq(25)
    f.height.should eq(16)
  end

  it "decode_at_least scales down as far as the box stays covered" do
    f = Images.decode_at_least(read("bmp_rgb24.bmp"), 8, 8).not_nil!
    f.width.should eq(13)
    f.height.should eq(8)
  end
end
