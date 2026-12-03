# QOI encoder for the synthetic benchmark set: reads a PNG (decoded by
# this library's own PNG decoder), encodes the pixels to QOI (RGB or
# RGBA), writes the file.
#
#   crystal run tools/qoi_encode.cr --release -- in.png out.qoi
#
# The encoder follows spec v1: index/diff/luma/rgb/rgba opcodes and
# runs (up to 62 pixels per chunk). It is intentionally simple —
# benchmark data generation, not a shipped codec.

require "../src/images-decode"

unless ARGV.size == 2
  STDERR.puts "usage: qoi_encode.cr in.png out.qoi"
  exit 2
end

data = File.read(ARGV[0]).to_slice
frame = Images.decode(data).not_nil!
w = frame.width
h = frame.height
rgba = frame.rgba

# Detect whether any pixel is non-opaque; QOI channels 3 vs 4.
has_alpha = false
i = 3
while i < rgba.size
  if rgba[i] != 255
    has_alpha = true
    break
  end
  i += 4
end
channels = has_alpha ? 4 : 3

outio = IO::Memory.new
outio.write "qoif".to_slice
buf = Bytes.new(10)
buf[0] = (w >> 24).to_u8
buf[1] = (w >> 16).to_u8
buf[2] = (w >> 8).to_u8
buf[3] = (w & 0xFF).to_u8
buf[4] = (h >> 24).to_u8
buf[5] = (h >> 16).to_u8
buf[6] = (h >> 8).to_u8
buf[7] = (h & 0xFF).to_u8
buf[8] = channels.to_u8
buf[9] = 0_u8 # colorspace: sRGB with ignored gamma
outio.write(buf)

index = Array(Int32).new(64 * 4, 0)
# Start from the spec's reset pixel (alpha matches the channel count).
r = 0_u8; g = 0_u8; b = 0_u8; a = has_alpha ? 0_u8 : 255_u8
run = 0

flush_run = ->(o : IO::Memory) do
  while run > 0
    n = run > 62 ? 62 : run
    o.write_byte(0xC0_u8 | (n - 1).to_u8)
    run -= n
  end
end

px_total = w.to_i64 * h
px_total.times do |pi|
  o = pi.to_i32! * 4
  pr = rgba[o]; pg = rgba[o + 1]; pb = rgba[o + 2]
  pa = rgba[o + 3]

  if pr == r && pg == g && pb == b && pa == a
    run += 1
    next
  end
  flush_run.call(outio)

  idx = (pr.to_i32 * 3 + pg.to_i32 * 5 + pb.to_i32 * 7 + pa.to_i32 * 11) & 63
  i4 = idx * 4
  if index[i4] == pr && index[i4 + 1] == pg && index[i4 + 2] == pb && index[i4 + 3] == pa
    outio.write_byte(idx.to_u8) # 0b00xxxxxx
  else
    index[i4] = pr; index[i4 + 1] = pg; index[i4 + 2] = pb; index[i4 + 3] = pa
    dr = pr.to_i32 - r.to_i32
    dg = pg.to_i32 - g.to_i32
    db = pb.to_i32 - b.to_i32
    da = pa.to_i32 - a.to_i32
    if da == 0 && -2 <= dr <= 1 && -2 <= dg <= 1 && -2 <= db <= 1
      outio.write_byte(0x40_u8 | ((dr + 2) << 4) | ((dg + 2) << 2) | (db + 2))
    elsif da == 0 && -32 <= dg <= 31 && -8 <= dr - dg <= 7 && -8 <= db - dg <= 7
      outio.write_byte(0x80_u8 | (dg + 32).to_u8)
      outio.write_byte((((dr - dg + 8) << 4) | (db - dg + 8)).to_u8)
    else
      if da == 0
        outio.write_byte(0xFE_u8)
        outio.write_byte(pr); outio.write_byte(pg); outio.write_byte(pb)
      else
        outio.write_byte(0xFF_u8)
        outio.write_byte(pr); outio.write_byte(pg); outio.write_byte(pb)
        outio.write_byte(pa)
      end
    end
  end
  r = pr; g = pg; b = pb; a = pa
end
flush_run.call(outio)
7.times { outio.write_byte(0_u8) }
outio.write_byte(1_u8)

File.write(ARGV[1], outio.to_slice)
puts "ok #{ARGV[1]} (#{w}x#{h}, channels #{channels}, #{outio.size} bytes)"
