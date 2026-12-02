# JPEG decoder — pure Crystal port of zune-jpeg (Rust, MIT/Apache-2.0/Zlib)
# by Eric Muchunu (etemesi254). Scalar pipeline: bitstream → Huffman →
# dequantize → IDCT (integer AAN-style) → upsample → color convert.
# Reference: reference/zune-jpeg (zune-jpeg 0.4.13).
#
# Entry points:
#   Images::JPEG.decode(bytes)            -> Images::Frame? (RGBA8)
#   Images::JPEG.probe(bytes)             -> Images::Size?

module Images
  module JPEG
    # Input colorspace of a JPEG image (subset of zune-core ColorSpace).
    enum ColorSpace
      Luma
      RGB
      YCbCr
      CMYK
      YCCK

      def num_components : Int32
        case self
        in Luma            then 1
        in RGB, YCbCr      then 3
        in CMYK, YCCK      then 4
        end
      end
    end

    # Byte reader over an in-memory buffer (ZByteReader equivalent).
    # Reads past the end return 0 and set `eof?` — the bitstream layer
    # relies on that lenient behavior and counts overreads.
    class Reader
      def initialize(@data : Bytes)
        @pos = 0
      end

      @[AlwaysInline]
      def get_u8 : UInt8
        return 0_u8 if @pos >= @data.size
        b = @data[@pos]
        @pos += 1
        b
      end

      # Read a byte or raise (header parsing paths).
      def get_u8_err : UInt8
        raise DecodeError.new("Exhausted data") if @pos >= @data.size
        get_u8
      end

      def get_u16_be_err : UInt16
        raise DecodeError.new("Exhausted data") if @pos + 2 > @data.size
        b0 = get_u8
        b1 = get_u8
        (b0.to_u16 << 8) | b1
      end

      # Fast 32-bit big-endian read for the bitstream refill path:
      # one bounds check, then an unchecked load (reads past the end
      # return 0, preserving the lenient get_u8 semantics).
      def get_u32_be : UInt32
        return 0_u32 if @pos + 4 > @data.size
        p = @data.to_unsafe + @pos
        @pos += 4
        (p[0].to_u32 << 24) | (p[1].to_u32 << 16) | (p[2].to_u32 << 8) | p[3].to_u32
      end

      def has?(n : Int) : Bool
        @pos + n <= @data.size
      end

      def skip(n : Int) : Nil
        @pos += n
        @pos = @data.size if @pos > @data.size
      end

      def rewind(n : Int) : Nil
        @pos -= n
        @pos = 0 if @pos < 0
      end

      def eof? : Bool
        @pos >= @data.size
      end

      # Compare `n` bytes at the current position against `str`
      # without consuming them.
      def peek_str?(n : Int, str : String) : Bool
        return false unless has?(n)
        n.times do |i|
          return false if @data[@pos + i] != str.byte_at(i)
        end
        true
      end

      # Copy `n` bytes at the current position without consuming them.
      def peek_bytes(n : Int) : Bytes
        avail = {@data.size - @pos, n}.min
        @data[@pos, avail]
      end

      def read_bytes(n : Int) : Bytes
        raise DecodeError.new("Exhausted data") unless has?(n)
        out = @data[@pos, n]
        @pos += n
        out
      end
    end
  end
end

require "./marker"
require "./components"
require "./misc"
require "./huffman"
require "./bitstream"
require "./idct"
require "./upsampler"
require "./color_convert"
require "./headers"
require "./decoder"
require "./mcu"
require "./mcu_prog"
require "./entry"
