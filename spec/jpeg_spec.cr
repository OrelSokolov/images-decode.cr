require "./spec_helper"

# Conformance specs: golden values cross-checked against libjpeg-turbo
# (PIL) and zune-jpeg 0.4.13 (byte-exact on this corpus, except CMYK
# where this port matches libjpeg-turbo and zune 0.4.21 diverges).

CORPUS = File.join(__DIR__, "..", "test_data")

def read(name)
  File.read(File.join(CORPUS, name)).to_slice
end

def px(frame, x, y)
  i = (y * frame.width + x) * 4
  {frame.rgba[i], frame.rgba[i + 1], frame.rgba[i + 2], frame.rgba[i + 3]}
end

describe "Images.sniff" do
  it "recognizes formats" do
    Images.sniff(read("tiny_1x1.jpg")).should eq(:jpeg)
    Images.sniff(Bytes.new(16, 0)).should be_nil
  end
end

describe "Images.probe" do
  it "reads dimensions without decoding" do
    s = Images.probe(read("baseline_420.jpg"))
    s.should_not be_nil
    s.not_nil!.width.should eq(97)
    s.not_nil!.height.should eq(61)
    s.not_nil!.format.should eq(:jpeg)
  end
end

describe "Images.decode JPEG" do
  it "decodes a 1x1 image exactly" do
    f = Images.decode(read("tiny_1x1.jpg")).not_nil!
    px(f, 0, 0).should eq({0, 0, 0, 255})
  end

  it "decodes baseline 4:2:0 against libjpeg-turbo goldens" do
    f = Images.decode(read("baseline_420.jpg")).not_nil!
    f.width.should eq(97)
    f.height.should eq(61)
    f.rgba.size.should eq(97 * 61 * 4)
    px(f, 0, 0).should eq({0, 0, 0, 255})
    px(f, 96, 60).should eq({96, 60, 156, 255})
  end

  it "decodes progressive 4:2:0 against libjpeg-turbo goldens" do
    f = Images.decode(read("progressive_420.jpg")).not_nil!
    px(f, 0, 0).should eq({0, 0, 2, 255})
    px(f, 96, 60).should eq({96, 60, 156, 255})
  end

  it "decodes grayscale" do
    f = Images.decode(read("grayscale.jpg")).not_nil!
    px(f, 0, 0).should eq({0, 0, 0, 255})
    px(f, 50, 30).should eq({80, 80, 80, 255})
  end

  it "decodes Adobe CMYK against libjpeg-turbo goldens" do
    f = Images.decode(read("cmyk.jpg")).not_nil!
    px(f, 30, 30).should eq({30, 30, 60, 255})
  end

  it "decodes every corpus file without raising" do
    Dir[File.join(CORPUS, "*.jpg")].each do |path|
      f = Images.decode(File.read(path).to_slice)
      f.should_not be_nil, path
      f = f.not_nil!
      f.width.should be > 0
      f.rgba.size.should eq(f.width * f.height * 4)
    end
  end

  it "returns nil for corrupt/truncated progressive data instead of raising" do
    # Half of a real progressive photo: best-effort or nil, never a raise.
    data = read("real_progressive.jpg")
    f = Images.decode(data)
    if f
      f.rgba.size.should eq(f.width * f.height * 4)
    end
  end

  it "is deterministic (decode twice → identical)" do
    data = read("noise_420.jpg")
    a = Images.decode(data).not_nil!
    b = Images.decode(data).not_nil!
    a.rgba.should eq(b.rgba)
  end
end

describe "Images.decode scaled" do
  it "decodes at 1/4 when max dimensions demand it" do
    f = Images.decode(read("baseline_420.jpg"), 32, 32).not_nil!
    f.width.should eq(25)   # ceil(97/4)
    f.height.should eq(16)  # ceil(61/4)
    f.rgba.size.should eq(25 * 16 * 4)
    # All alpha opaque.
    (3...f.rgba.size).step(4).all? { |i| f.rgba[i] == 255 }.should be_true
  end

  it "does not scale when the image already fits" do
    f = Images.decode(read("baseline_420.jpg"), 1000, 1000).not_nil!
    f.width.should eq(97)
    f.height.should eq(61)
  end

  it "produces near-flat averages for flat source regions" do
    # Scale 4 (DCT-domain reduced IDCT, byte-exact vs libjpeg-turbo):
    # the top-left output ≈ the near-black block average, the
    # bottom-right one matches the full-res corner pixel.
    f = Images.decode(read("baseline_420.jpg"), 32, 32).not_nil! # scale 4
    f.width.should eq(25)
    f.height.should eq(16)
    i = 0
    {f.rgba[i], f.rgba[i + 1], f.rgba[i + 2]}.should eq({2, 2, 4})
    j = ((f.height - 1) * f.width + f.width - 1) * 4
    {f.rgba[j], f.rgba[j + 1], f.rgba[j + 2]}.should eq({96, 60, 156})
    f.rgba[j + 3].should eq(255)
  end
end

describe "Images.decode_at_least" do
  it "picks the largest step that still covers the box" do
    # 97×61, box 40×40: 1/2 → 49×31 (31 < 40) ✗, full → 97×61 ✓
    f = Images.decode_at_least(read("baseline_420.jpg"), 40, 40).not_nil!
    f.width.should eq(97)
    f.height.should eq(61)
  end

  it "scales down as far as the box stays covered" do
    # 97×61, box 8×8: 1/8 → 13×8 ✓ (both ≥ 8)
    f = Images.decode_at_least(read("baseline_420.jpg"), 8, 8).not_nil!
    f.width.should eq(13)
    f.height.should eq(8)
  end

  it "falls to the full frame when the source is smaller than the box" do
    f = Images.decode_at_least(read("odd_7x5.jpg"), 100, 100).not_nil!
    f.width.should eq(7)
    f.height.should eq(5)
  end
end
