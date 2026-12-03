require "./spec_helper"

# GIF conformance: corpus files decode byte-exact against PIL goldens
# (first frame). Interlaced/transparency files come from the manual
# writer in tools/gen_gif_corpus.py.

describe "Images.sniff GIF" do
  it "recognizes GIF" do
    Images.sniff(read("gif_rgb.gif")).should eq(:gif)
  end
end

describe "Images.probe GIF" do
  it "reads dimensions without decoding" do
    s = Images.probe(read("gif_rgb.gif")).not_nil!
    s.width.should eq(97)
    s.height.should eq(61)
    s.format.should eq(:gif)
  end
end

describe "Images.decode GIF" do
  it "decodes every corpus file byte-exact against its golden" do
    Dir[File.join(CORPUS, "gif_*.gif")].sort.each do |path|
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

  it "decodes the first frame of an animated GIF" do
    f = Images.decode(read("gif_anim.gif")).not_nil!
    f.width.should eq(33)
    f.height.should eq(31)
    # First-frame pixel: the animated corpus starts from the k=0 frame.
    g = File.read(File.join(CORPUS, "gif_anim.gif.golden")).to_slice
    f.rgba.should eq(g[(g.index(0x0A).not_nil! + 1)..])
  end

  it "returns nil for corrupt data instead of raising" do
    data = read("gif_rgb.gif")
    # Truncated mid-stream.
    Images.decode(data[0, data.size // 2].to_slice).should be_nil
    # Corrupt the magic.
    corrupt = data.dup
    corrupt[0] = 'X'.ord.to_u8
    Images.decode(corrupt.to_slice).should be_nil
    # Trailer only — no image data.
    Images.decode(data[0, 13].to_slice).should be_nil
  end
end

describe "Images.decode GIF scaled" do
  it "decodes at 1/4 when max dimensions demand it" do
    f = Images.decode(read("gif_rgb.gif"), 32, 32).not_nil!
    f.width.should eq(25)
    f.height.should eq(16)
  end

  it "decode_at_least scales down as far as the box stays covered" do
    f = Images.decode_at_least(read("gif_rgb.gif"), 8, 8).not_nil!
    f.width.should eq(13)
    f.height.should eq(8)
  end
end
