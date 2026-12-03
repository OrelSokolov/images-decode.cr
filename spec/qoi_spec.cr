require "./spec_helper"

# QOI conformance: corpus files decode byte-exact against goldens
# (source pixels; corpus written by tools/gen_qoi_corpus.py).

describe "Images.sniff QOI" do
  it "recognizes QOI" do
    Images.sniff(read("qoi_rgb8.qoi")).should eq(:qoi)
  end
end

describe "Images.probe QOI" do
  it "reads dimensions without decoding" do
    s = Images.probe(read("qoi_rgb8.qoi")).not_nil!
    s.width.should eq(97)
    s.height.should eq(61)
    s.format.should eq(:qoi)
  end
end

describe "Images.decode QOI" do
  it "decodes every corpus file byte-exact against its golden" do
    Dir[File.join(CORPUS, "qoi_*.qoi")].sort.each do |path|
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

  it "returns nil for corrupt data instead of raising" do
    data = read("qoi_rgb8.qoi")
    # Truncate mid-stream.
    Images.decode(data[0, data.size // 2].to_slice).should be_nil
    # Corrupt the header magic.
    corrupt = data.dup
    corrupt[0] = 'x'.ord.to_u8
    Images.decode(corrupt.to_slice).should be_nil
    # Corrupt the end marker.
    corrupt = data.dup
    corrupt[corrupt.size - 1] = 0_u8
    Images.decode(corrupt.to_slice).should be_nil
  end

  it "is deterministic (decode twice → identical)" do
    data = read("qoi_noise_rgb.qoi")
    a = Images.decode(data).not_nil!
    b = Images.decode(data).not_nil!
    a.rgba.should eq(b.rgba)
  end
end

describe "Images.decode QOI scaled" do
  it "decodes at 1/4 when max dimensions demand it" do
    f = Images.decode(read("qoi_rgb8.qoi"), 32, 32).not_nil!
    f.width.should eq(25)
    f.height.should eq(16)
    f.rgba.size.should eq(25 * 16 * 4)
  end

  it "decode_at_least scales down as far as the box stays covered" do
    f = Images.decode_at_least(read("qoi_rgb8.qoi"), 8, 8).not_nil!
    f.width.should eq(13)
    f.height.should eq(8)
  end
end
