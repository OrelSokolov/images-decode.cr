# images.cr — pure Crystal image decoding.
#
# JPEG: faithful scalar port of zune-jpeg (Rust) by way of
# reference/zune-jpeg — bitstream, Huffman, IDCT, upsampling and
# color conversion. See src/jpeg/ for the ported modules.
#
# Public API:
#
#   Images.decode(bytes)              # -> Images::Frame? (RGBA8)
#   Images.decode(bytes, max_w, max_h) # scaled decode (1/2..1/8, DCT-domain)
#   Images.probe(bytes)               # -> {width, height} without decode
#   Images.sniff(bytes)               # -> Symbol? format

module Images
  VERSION = "0.1.0"

  # A decoded image: `width`×`height` straight-alpha RGBA8
  # (`rgba.size == width * height * 4`).
  record Frame, width : Int32, height : Int32, rgba : Bytes

  # Header probe result.
  record Size, width : Int32, height : Int32, format : Symbol

  class DecodeError < Exception
  end

  # Decode a full image to RGBA8; nil = undecodable.
  def self.decode(bytes : Bytes, max_w : Int32? = nil, max_h : Int32? = nil) : Frame?
    case sniff(bytes)
    when :jpeg
      Images::JPEG.decode(bytes, max_w, max_h)
    when :png
      Images::PNG.decode(bytes, max_w, max_h)
    when :qoi
      Images::QOI.decode(bytes, max_w, max_h)
    when :bmp
      Images::BMP.decode(bytes, max_w, max_h)
    when :gif
      Images::GIF.decode(bytes, max_w, max_h)
    else
      nil
    end
  end

  # Scaled decode bounded below — the frame covers min_w×min_h (a
  # display box); see Images::JPEG.decode_at_least.
  def self.decode_at_least(bytes : Bytes, min_w : Int32,
                           min_h : Int32) : Frame?
    case sniff(bytes)
    when :jpeg
      Images::JPEG.decode_at_least(bytes, min_w, min_h)
    when :png
      Images::PNG.decode_at_least(bytes, min_w, min_h)
    when :qoi
      Images::QOI.decode_at_least(bytes, min_w, min_h)
    when :bmp
      Images::BMP.decode_at_least(bytes, min_w, min_h)
    when :gif
      Images::GIF.decode_at_least(bytes, min_w, min_h)
    else
      nil
    end
  end

  # Pixel dimensions without full decode; nil = unknown.
  def self.probe(bytes : Bytes) : Size?
    case sniff(bytes)
    when :jpeg
      Images::JPEG.probe(bytes)
    when :png
      Images::PNG.probe(bytes)
    when :qoi
      Images::QOI.probe(bytes)
    when :bmp
      Images::BMP.probe(bytes)
    when :gif
      Images::GIF.probe(bytes)
    end
  end

  # Magic-byte format sniffer; nil = not a recognized image.
  def self.sniff(bytes : Bytes) : Symbol?
    return nil if bytes.size < 12
    case
    when bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF
      :jpeg
    when bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E &&
         bytes[3] == 0x47 && bytes[4] == 0x0D && bytes[5] == 0x0A &&
         bytes[6] == 0x1A && bytes[7] == 0x0A
      :png
    when bytes[0] == 'G'.ord && bytes[1] == 'I'.ord && bytes[2] == 'F'.ord
      :gif
    when bytes[0] == 'B'.ord && bytes[1] == 'M'.ord
      :bmp
    when bytes[0] == 'R'.ord && bytes[1] == 'I'.ord && bytes[2] == 'F'.ord &&
         bytes[3] == 'F'.ord && bytes[8] == 'W'.ord && bytes[9] == 'E'.ord &&
         bytes[10] == 'B'.ord && bytes[11] == 'P'.ord
      :webp
    when bytes[0] == 'q'.ord && bytes[1] == 'o'.ord && bytes[2] == 'i'.ord &&
         bytes[3] == 'f'.ord
      :qoi
    else
      nil
    end
  end
end

require "./jpeg/jpeg"
require "./png/png"
require "./qoi/qoi"
require "./bmp/bmp"
require "./gif/gif"
