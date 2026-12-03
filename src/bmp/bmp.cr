# BMP decoder — BITMAPCOREHEADER / INFOHEADER / V4 / V5, bottom-up and
# top-down rows, 1/4/8-bit palettes, 16/24/32 bpp BI_RGB, BI_BITFIELDS
# masks and BI_RLE4/RLE8. Pure Crystal, zero dependencies.
#
# Entry points:
#   Images::BMP.decode(bytes)                -> Images::Frame? (RGBA8)
#   Images::BMP.decode(bytes, max_w, max_h)  -> scaled (1/2, 1/4, 1/8)
#   Images::BMP.probe(bytes)                 -> Images::Size?
module Images
  module BMP
    class Decoder
      getter width : Int32 = 0
      getter height : Int32 = 0   # always positive here
      getter top_down : Bool = false
      getter bpp : Int32 = 0
      getter width_out : Int32 = 0
      getter height_out : Int32 = 0

      @pixel_offset : Int32 = 0
      @palette : Bytes = Bytes.new(0) # BGRA quadruplets
      @rle : Bool = false
      # Bitfields (16/32 bpp BI_BITFIELDS): {mask, shift, width} × 4.
      @field_r : {UInt32, Int32, Int32} = {0_u32, 0_i32, 0_i32}
      @field_g : {UInt32, Int32, Int32} = {0_u32, 0_i32, 0_i32}
      @field_b : {UInt32, Int32, Int32} = {0_u32, 0_i32, 0_i32}
      @field_a : {UInt32, Int32, Int32} = {0_u32, 0_i32, 0_i32}
      @has_alpha_mask : Bool = false
      @headers_done = false

      def initialize(@data : Bytes)
      end

      def decode_headers : Nil
        return if @headers_done
        d = @data
        raise DecodeError.new("bmp: too small") if d.size < 14
        raise DecodeError.new("bmp: bad magic") if d[0] != 'B'.ord.to_u8 || d[1] != 'M'.ord.to_u8
        @pixel_offset = u32le(d, 10).to_i32

        header_size = u32le(d, 14).to_i32
        case
        when header_size == 12 # BITMAPCOREHEADER
          raise DecodeError.new("bmp: truncated") if d.size < 14 + 12
          @width = i16le(d, 18)
          h = i16le(d, 20)
          @bpp = u16le(d, 24)
          @top_down = false
          @height = h.abs
          parse_core_palette(d)
          @pixel_offset = 14 + 12 + @palette.size if @pixel_offset < 14 + 12
        when header_size == 40 || header_size == 108 || header_size == 124
          # BITMAPINFOHEADER / V4 / V5 (the extra fields do not affect
          # decoding; masks are at a fixed offset for V4/V5, or right
          # after the header for INFO+BITFIELDS).
          need = 14 + 40
          raise DecodeError.new("bmp: truncated") if d.size < need
          @width = i32le(d, 18)
          h = i32le(d, 22)
          @top_down = h < 0
          @height = h.abs
          @bpp = u16le(d, 28)
          compression = u32le(d, 30).to_i32
          raise DecodeError.new("bmp: zero dimension") if width < 1 || height < 1
          raise DecodeError.new("bmp: image too large") if
            width.to_i64 * height * 4 > Int32::MAX
          case compression
          when 0 # BI_RGB
            nil
          when 3 # BI_BITFIELDS (masks follow the header for INFO)
            parse_bitfields(d, header_size)
          when 1, 2 # RLE8 / RLE4 (8/4 bpp only)
            @rle = true
            raise DecodeError.new("bmp: RLE needs 8bpp") if compression == 1 && bpp != 8
            raise DecodeError.new("bmp: RLE needs 4bpp") if compression == 2 && bpp != 4
          else
            raise DecodeError.new("bmp: unsupported compression #{compression}")
          end
          colors_used = u32le(d, 46).to_i32
          parse_info_palette(d, header_size, colors_used) if bpp <= 8
          set_default_fields if bpp == 16 || bpp == 32
        else
          raise DecodeError.new("bmp: bad header size #{header_size}")
        end

        raise DecodeError.new("bmp: bad bit depth #{bpp}") unless
          {1, 4, 8, 16, 24, 32}.includes?(bpp)
        @headers_done = true
      end

      def decode(scale : Int32 = 1) : Bytes
        decode_headers
        rgba = Bytes.new(width * height * 4)
        if @rle
          decode_rle(rgba)
        else
          decode_rows(rgba)
        end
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

      # --- Row decoding -----------------------------------------------------

      private def decode_rows(rgba : Bytes) : Nil
        d = @data
        row_bytes = (width * bpp + 31) // 32 * 4 # padded to 4 bytes
        out = rgba.to_unsafe
        height.times do |j|
          y = top_down ? j : (height - 1 - j)
          src = @pixel_offset + j * row_bytes
          raise DecodeError.new("bmp: truncated pixel data") if src + row_bytes > d.size
          dst = out + y * width * 4
          expand_row(d, src, dst, width)
        end
      end

      private def expand_row(d : Bytes, src : Int32, dst : Pointer(UInt8),
                             n : Int32) : Nil
        p = d.to_unsafe + src
        case bpp
        when 24
          i = 0
          while i < n
            o = i &* 4
            dst[o] = p[2]
            dst[o &+ 1] = p[1]
            dst[o &+ 2] = p[0]
            dst[o &+ 3] = 255_u8
            p += 3
            i &+= 1
          end
        when 32
          i = 0
          while i < n
            o = i &* 4
            px = u32le_ptr(p)
            dst[o] = scale_channel(px, @field_r)
            dst[o &+ 1] = scale_channel(px, @field_g)
            dst[o &+ 2] = scale_channel(px, @field_b)
            dst[o &+ 3] = @has_alpha_mask ? scale_channel(px, @field_a) : 255_u8
            p += 4
            i &+= 1
          end
        when 16
          i = 0
          while i < n
            o = i &* 4
            px = (p[0].to_u32) | (p[1].to_u32 << 8)
            dst[o] = scale_channel(px, @field_r)
            dst[o &+ 1] = scale_channel(px, @field_g)
            dst[o &+ 2] = scale_channel(px, @field_b)
            dst[o &+ 3] = @has_alpha_mask ? scale_channel(px, @field_a) : 255_u8
            p += 2
            i &+= 1
          end
        when 8
          pal = @palette.to_unsafe
          i = 0
          while i < n
            v = p[i].to_i32 &* 4
            o = i &* 4
            dst[o] = pal[v]
            dst[o &+ 1] = pal[v &+ 1]
            dst[o &+ 2] = pal[v &+ 2]
            dst[o &+ 3] = pal[v &+ 3]
            i &+= 1
          end
        when 1, 4
          pal = @palette.to_unsafe
          i = 0
          while i < n
            if bpp == 1
              v = (p[i >> 3] >> (7 - (i & 7))) & 1
            else
              v = (p[i >> 1] >> (4 - 4 * (i & 1))) & 0xF
            end
            q = v &* 4
            o = i &* 4
            dst[o] = pal[q]
            dst[o &+ 1] = pal[q &+ 1]
            dst[o &+ 2] = pal[q &+ 2]
            dst[o &+ 3] = pal[q &+ 3]
            i &+= 1
          end
        else
          raise DecodeError.new("bmp: bad bpp")
        end
      end

      # --- RLE decoding -----------------------------------------------------

      private def decode_rle(rgba : Bytes) : Nil
        d = @data
        dp = d.to_unsafe
        size = d.size
        out = rgba.to_unsafe
        row_bytes = width * 4
        x = 0
        y = 0 # output (bottom-up) coordinates
        pos = @pixel_offset

        # RLE payloads are bottom-up: payload row `y` is visual row
        # height-1-y (deltas move visually upwards).
        fill_run = ->(count : Int32, index : Int32) do
          pal = @palette.to_unsafe
          q = index &* 4
          count.times do
            break if x >= width
            o = (height - 1 - y) * row_bytes + x * 4
            out[o] = pal[q]
            out[o &+ 1] = pal[q &+ 1]
            out[o &+ 2] = pal[q &+ 2]
            out[o &+ 3] = pal[q &+ 3]
            x &+= 1
          end
        end

        while y < height
          raise DecodeError.new("bmp: truncated RLE") if pos + 2 > size
          count = dp[pos].to_i32
          value = dp[pos + 1].to_i32
          pos &+= 2
          if count > 0
            if bpp == 8
              fill_run.call(count, value)
            else # RLE4: alternate nibbles of `value`
              cnt = count
              v = value
              while cnt > 0 && x < width
                hi = (v >> 4) & 0xF
                lo = v & 0xF
                fill_run.call(1, hi)
                cnt &-= 1
                break if cnt == 0 || x >= width
                fill_run.call(1, lo)
                cnt &-= 1
              end
            end
          else
            case value
            when 0   then x = 0; y &+= 1          # end of line
            when 1   then break                    # end of bitmap
            when 2                                        # delta
              raise DecodeError.new("bmp: truncated RLE delta") if pos + 2 > size
              dx = dp[pos].to_i32
              dy = dp[pos + 1].to_i32
              pos &+= 2
              x &+= dx
              y &+= dy
              raise DecodeError.new("bmp: RLE delta out of bounds") if x > width || y >= height
            else        # absolute run (pixel count in nibbles for RLE4;
                        # byte count for RLE8; padded to 2-byte boundary)
              n = value.to_i32
              raise DecodeError.new("bmp: truncated RLE data") if pos + n > size
              if bpp == 8
                n.times { |k| fill_run.call(1, dp[pos + k].to_i32) }
                pos &+= (n + 1) & ~1
              else
                k = 0
                while k < n && x < width
                  byte = dp[pos + (k >> 1)]
                  v = k & 1 == 0 ? (byte >> 4) & 0xF : byte & 0xF
                  fill_run.call(1, v.to_i32)
                  k &+= 1
                end
                # ceil(n/2) bytes, padded to a 2-byte boundary.
                pos &+= (((n + 1) >> 1) + 1) & ~1
              end
            end
          end
        end
      end

      # --- Palette / bitfields ----------------------------------------------

      private def parse_core_palette(d : Bytes) : Nil
        return unless bpp <= 8
        count = 1 << bpp
        off = 26
        raise DecodeError.new("bmp: truncated palette") if off + count * 3 > d.size
        pal = Bytes.new(count * 4, 255_u8)
        count.times do |i|
          pal[i * 4] = d[off + i * 3 + 2]     # R
          pal[i * 4 + 1] = d[off + i * 3 + 1] # G
          pal[i * 4 + 2] = d[off + i * 3]     # B
          # no alpha byte in core palettes — stays 255
        end
        @palette = pal
      end

      private def parse_info_palette(d : Bytes, header_size : Int32,
                                      colors_used : Int32) : Nil
        count = colors_used == 0 ? (1 << bpp) : colors_used
        count = {count, 1 << bpp}.min
        off = 14 + {header_size, 40}.max == 14 + header_size ? 14 + header_size : 14 + header_size
        # Masks may sit between the header and the palette for BI_BITFIELDS.
        off += 12 if header_size == 40 && bitfields_follow?
        raise DecodeError.new("bmp: truncated palette") if off + count * 4 > d.size
        # The fourth palette byte is reserved (not alpha) — always opaque.
        pal = Bytes.new((1 << bpp) * 4, 255_u8)
        count.times do |i|
          q = off + i * 4
          pal[i * 4] = d[q + 2]     # R
          pal[i * 4 + 1] = d[q + 1] # G
          pal[i * 4 + 2] = d[q]     # B
        end
        @palette = pal
      end

      # Whether BI_BITFIELDS masks follow a BITMAPINFOHEADER (they are
      # inside V4/V5 headers at a fixed offset instead).
      private def bitfields_follow? : Bool
        @field_r[0] != 0 || @field_g[0] != 0 || @field_b[0] != 0
      end

      private def parse_bitfields(d : Bytes, header_size : Int32) : Nil
        off = case header_size
        when 40   then 14 + 40
        when 108  then 14 + 40 # V4: masks at offset 40 within the header
        when 124  then 14 + 40 # V5: same
        else raise DecodeError.new("bmp: bad header")
        end
        raise DecodeError.new("bmp: truncated bitfields") if off + 12 > d.size
        @field_r = make_field(u32le(d, off))
        @field_g = make_field(u32le(d, off + 4))
        @field_b = make_field(u32le(d, off + 8))
        @has_alpha_mask = false
        # Optional fourth mask (BI_ALPHABITFIELDS / V4 alpha).
        if header_size == 40
          if off + 16 <= d.size && u32le(d, off + 12) != 0
            @field_a = make_field(u32le(d, off + 12))
            @has_alpha_mask = true
          end
        else
          if u32le(d, off + 12) != 0
            @field_a = make_field(u32le(d, off + 12))
            @has_alpha_mask = true
          end
        end
        set_default_fields
      end

      # Fill defaults for missing/zero masks (5-5-5 for 16bpp, 8-8-8 for
      # 32bpp) so BI_BITFIELDS-less paths still decode.
      private def set_default_fields : Nil
        if bpp == 16
          @field_r = {0x7C00_u32, 10, 5} if @field_r[0] == 0
          @field_g = {0x03E0_u32, 5, 5} if @field_g[0] == 0
          @field_b = {0x001F_u32, 0, 5} if @field_b[0] == 0
        else
          @field_r = {0x00FF0000_u32, 16, 8} if @field_r[0] == 0
          @field_g = {0x0000FF00_u32, 8, 8} if @field_g[0] == 0
          @field_b = {0x000000FF_u32, 0, 8} if @field_b[0] == 0
        end
      end

      private def make_field(mask : UInt32) : {UInt32, Int32, Int32}
        return {0_u32, 0_i32, 0_i32} if mask == 0
        shift = 0
        m = mask
        while m & 1 == 0
          shift &+= 1
          m >>= 1
        end
        width = 0_i32
        while m != 0
          width &+= 1
          m >>= 1
        end
        {mask, shift, width}
      end

      private def scale_channel(px : UInt32, field : {UInt32, Int32, Int32}) : UInt8
        mask, shift, width = field
        v = (px & mask) >> shift
        if width >= 8
          # Keep the high 8 bits of the value.
          (v >> (width - 8)).to_u8
        elsif width == 0
          0_u8
        else
          # Bit replication: widen width bits to 8.
          v8 = v
          shift8 = 8 - width
          v8 = (v8 << shift8) | (v8 >> (2 * width - 8)) if width > 0
          v8.to_u8
        end
      end

      private def u32le(d : Bytes, off : Int32) : UInt32
        d[off].to_u32 | (d[off + 1].to_u32 << 8) | (d[off + 2].to_u32 << 16) |
          (d[off + 3].to_u32 << 24)
      end

      private def u32le_ptr(p : Pointer(UInt8)) : UInt32
        p[0].to_u32 | (p[1].to_u32 << 8) | (p[2].to_u32 << 16) | (p[3].to_u32 << 24)
      end

      private def u16le(d : Bytes, off : Int32) : Int32
        d[off].to_i32 | (d[off + 1].to_i32 << 8)
      end

      private def i16le(d : Bytes, off : Int32) : Int32
        v = u16le(d, off)
        v >= 0x8000 ? v - 0x10000 : v
      end

      private def i32le(d : Bytes, off : Int32) : Int32
        u32le(d, off).to_i32! # reinterpret: top-down heights are negative
      end
    end
  end
end

require "./entry"
