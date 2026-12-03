# QOI decoder — "Quite OK Image" format (spec v1, 2021, public domain /
# MIT dual-licensed reference by Dominic Szablewski). Lossless RGBA8;
# the chunk stream is a direct decoder loop over index/diff/luma/run
# opcodes, trivially portable to Crystal with zero dependencies.
#
# Entry points:
#   Images::QOI.decode(bytes)                -> Images::Frame? (RGBA8)
#   Images::QOI.decode(bytes, max_w, max_h)  -> scaled (1/2, 1/4, 1/8)
#   Images::QOI.probe(bytes)                 -> Images::Size?
module Images
  module QOI
    MAGIC = Bytes['q'.ord.to_u8, 'o'.ord.to_u8, 'i'.ord.to_u8, 'f'.ord.to_u8]

    class Decoder
      getter width : Int32 = 0
      getter height : Int32 = 0
      getter channels : Int32 = 0
      getter width_out : Int32 = 0
      getter height_out : Int32 = 0

      def initialize(@data : Bytes)
      end

      def decode_headers : Nil
        d = @data
        raise DecodeError.new("qoi: too small") if d.size < 22
        4.times do |i|
          raise DecodeError.new("qoi: bad magic") if d[i] != MAGIC[i]
        end
        @width = u32be(d, 4)
        @height = u32be(d, 8)
        @channels = d[12].to_i32
        raise DecodeError.new("qoi: bad channels") unless channels == 3 || channels == 4
        # colorspace byte at 13 is advisory; ignore.
        raise DecodeError.new("qoi: zero dimension") if width < 1 || height < 1
        raise DecodeError.new("qoi: image too large") if
          width.to_i64 * height * 4 > Int32::MAX
      end

      def decode(scale : Int32 = 1) : Bytes
        decode_headers
        d = @data
        dp = d.to_unsafe
        size = d.size
        total = width.to_i64 * height
        rgba = Bytes.new(total.to_i32 * 4)
        outp = rgba.to_unsafe

        # 64-slot previously-seen-pixel cache (pointer access, no
        # bounds checks in the hot loop).
        index = Bytes.new(64 * 4)
        ip = index.to_unsafe

        r = 0_u8; g = 0_u8; b = 0_u8; a = channels == 4 ? 0_u8 : 255_u8
        pos = 14
        out_pos = 0_i64
        # The 8-byte end marker terminates the stream; the last chunk
        # must leave at least 8 bytes.
        limit = size - 8
        while out_pos < total
          raise DecodeError.new("qoi: truncated stream") if pos >= limit
          b1 = dp[pos]
          pos &+= 1
          if b1 == 0xFE # RGB
            raise DecodeError.new("qoi: truncated chunk") if pos + 3 > size
            r = dp[pos]; g = dp[pos &+ 1]; b = dp[pos &+ 2]
            pos &+= 3
          elsif b1 == 0xFF # RGBA
            raise DecodeError.new("qoi: truncated chunk") if pos + 4 > size
            r = dp[pos]; g = dp[pos &+ 1]; b = dp[pos &+ 2]; a = dp[pos &+ 3]
            pos &+= 4
          else
            tag = b1 & 0xC0
            if tag == 0x00 # index (0b00xxxxxx)
              i = (b1 & 0x3F).to_i32 &* 4
              r = ip[i]; g = ip[i &+ 1]; b = ip[i &+ 2]; a = ip[i &+ 3]
            elsif tag == 0x40 # diff (0b01xxxxxx)
              r &+= ((b1 >> 4) & 0x3).to_i8 - 2
              g &+= ((b1 >> 2) & 0x3).to_i8 - 2
              b &+= (b1 & 0x3).to_i8 - 2
            elsif tag == 0x80 # luma (0b10xxxxxx)
              b2 = dp[pos]
              pos &+= 1
              dg = (b1 & 0x3F).to_i8 - 32
              dr_dg = ((b2 >> 4) & 0xF).to_i8 - 8
              db_dg = (b2 & 0xF).to_i8 - 8
              g &+= dg
              r &+= dg &+ dr_dg
              b &+= dg &+ db_dg
            else # run (0b11xxxxxx): repeat the previous pixel 1..62 times
              run = (b1 & 0x3F).to_i64 &+ 1
              # Long runs fill 4 bytes at a time via a broadcast u32
              # (little-endian: r first). The plain 4-byte store loop
              # auto-vectorizes well; a hand-written u64-broadcast
              # variant measured ~30% slower on flat content.
              u = (a.to_u32 << 24) | (b.to_u32 << 16) | (g.to_u32 << 8) | r.to_u32
              while run > 0 && out_pos < total
                dst = outp + out_pos &* 4
                dst.copy_from(pointerof(u).unsafe_as(Pointer(UInt8)), 4)
                out_pos &+= 1
                run &-= 1
              end
              next
            end
          end
          o = out_pos &* 4
          outp[o] = r
          outp[o &+ 1] = g
          outp[o &+ 2] = b
          outp[o &+ 3] = a
          out_pos &+= 1
          i = (r.to_i32 * 3 + g.to_i32 * 5 + b.to_i32 * 7 + a.to_i32 * 11) & 63
          i4 = i &* 4
          ip[i4] = r; ip[i4 &+ 1] = g; ip[i4 &+ 2] = b; ip[i4 &+ 3] = a
        end

        # End marker check.
        raise DecodeError.new("qoi: missing end marker") if
          pos + 8 > size || !(d[pos, 8] == Bytes[0, 0, 0, 0, 0, 0, 0, 1])

        if scale > 1
          rgba, w, h = Images::Scale.box_average(rgba, width, height, scale)
          @width_out = w
          @height_out = h
          rgba
        else
          @width_out = width
          @height_out = height
          rgba
        end
      end

      # --- Internals -------------------------------------------------------

      private def u32be(d : Bytes, off : Int32) : Int32
        (d[off].to_i32 << 24) | (d[off + 1].to_i32 << 16) |
          (d[off + 2].to_i32 << 8) | d[off + 3].to_i32
      end
    end
  end
end

require "./entry"
