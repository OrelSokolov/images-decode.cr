# Expansion of unfiltered PNG scanlines to RGBA8. Contiguous rows (the
# non-interlaced case and full-width passes) go through tight per-format
# row loops; scattered Adam7 pixels go through a generic per-pixel path
# (interlaced files are rare — correctness first).
module Images
  module PNG
    class Expander
      # Scale factors for sub-8-bit grayscale samples (bit replication).
      DEPTH_SCALE = {0, 255, 85, 0, 17, 0, 0, 0}

      def initialize(@color_type : ColorType, @bit_depth : Int32,
                     @palette : Bytes, @trns_idx : Array(UInt8)?,
                     @trns_gray : Int32?, @trns_rgb : {Int32, Int32, Int32}?)
      end

      # Expand `rows` scanlines starting at `src_off` in `src` (each row
      # is 1 filter byte + row bytes — the filter byte was already
      # consumed by unfiltering, rows start at src_off with a byte to
      # skip). Pixels land at (x0 + i*dx, y0 + j*dy) on the `width`-wide
      # canvas in `dst`.
      def pass(src : Bytes, src_off : Int32, dst : Bytes, pw : Int32,
               ph : Int32, x0 : Int32, y0 : Int32, dx : Int32, dy : Int32,
               width : Int32, row_bytes : Int32) : Nil
        contiguous = dx == 1 && x0 == 0 && pw == width
        stride = row_bytes + 1
        if contiguous
          dst_ptr = dst.to_unsafe
          ph.times do |j|
            row = src.to_unsafe + src_off + j * stride + 1
            drow = dst_ptr + (y0 + j * dy) * width * 4
            expand_row(row, drow, pw)
          end
        else
          ph.times do |j|
            row = src.to_unsafe + src_off + j * stride + 1
            y = y0 + j * dy
            pw.times do |i|
              x = x0 + i * dx
              di = (y * width + x) * 4
              put_pixel(row, i, dst.to_unsafe + di)
            end
          end
        end
      end

      # Row dispatch: one case per row, tight loops inside.
      private def expand_row(row : Pointer(UInt8), drow : Pointer(UInt8),
                             n : Int32) : Nil
        case @color_type
        in .gray?
          case @bit_depth
          when 8     then row_gray8(row, drow, n)
          when 16    then row_gray16(row, drow, n)
          when 1, 2, 4
            row_subbyte(row, drow, n, false)
          end
        in .rgb?
          if @bit_depth == 16
            row_rgb16(row, drow, n)
          else
            row_rgb8(row, drow, n)
          end
        in .indexed?
          if @bit_depth == 8
            row_pal8(row, drow, n)
          else
            row_subbyte(row, drow, n, true)
          end
        in .gray_alpha?
          if @bit_depth == 16
            row_ga16(row, drow, n)
          else
            row_ga8(row, drow, n)
          end
        in .rgba?
          if @bit_depth == 16
            row_rgba16(row, drow, n)
          else
            row_rgba8(row, drow, n)
          end
        end
      end

      # Pixel writes below are packed u32 stores (RGBA in little-endian
      # byte order = A<<24 | B<<16 | G<<8 | R); the tRNS branch is
      # hoisted out of the loop instead of tested per pixel.

      private def row_gray8(row : Pointer(UInt8), d : Pointer(UInt8),
                            n : Int32) : Nil
        trns = @trns_gray
        out32 = d.as(Pointer(UInt32))
        if trns
          i = 0
          while i < n
            g = row[i].to_u32
            out32[i] = g == trns.to_u32 ? (g << 16) | (g << 8) | g : 0xFF000000_u32 | (g << 16) | (g << 8) | g
            i += 1
          end
        else
          # Two pixels per u64 store: g * 0x01010101 replicates the
          # sample across R/G/B; the alpha bytes are OR-ed in.
          out64 = d.as(Pointer(UInt64))
          i = 0
          m = n &- 1
          while i < m
            g1 = row[i].to_u64
            g2 = row[i &+ 1].to_u64
            lo = g1 &* 0x01010101_u64 | 0xFF000000_u64
            hi = g2 &* 0x01010101_u64 | 0xFF000000_u64
            out64[i >> 1] = lo | hi << 32
            i &+= 2
          end
          while i < n
            g = row[i].to_u32
            out32[i] = 0xFF000000_u32 | (g << 16) | (g << 8) | g
            i += 1
          end
        end
      end

      private def row_gray16(row : Pointer(UInt8), d : Pointer(UInt8),
                             n : Int32) : Nil
        trns = @trns_gray
        out32 = d.as(Pointer(UInt32))
        i = 0
        while i < n
          hi = row[i &* 2].to_u32
          if trns && ((hi << 8) | row[i &* 2 &+ 1]) == trns
            out32[i] = (hi << 16) | (hi << 8) | hi
          else
            out32[i] = 0xFF000000_u32 | (hi << 16) | (hi << 8) | hi
          end
          i += 1
        end
      end

      private def row_rgb8(row : Pointer(UInt8), d : Pointer(UInt8),
                           n : Int32) : Nil
        trns = @trns_rgb
        out32 = d.as(Pointer(UInt32))
        if trns
          t0 = trns[0].to_u32
          t1 = trns[1].to_u32
          t2 = trns[2].to_u32
          i = 0
          while i < n
            r = row[i &* 3].to_u32
            g = row[i &* 3 &+ 1].to_u32
            b = row[i &* 3 &+ 2].to_u32
            out32[i] = (r == t0 && g == t1 && b == t2) ? (b << 16) | (g << 8) | r : 0xFF000000_u32 | (b << 16) | (g << 8) | r
            i += 1
          end
        else
          i = 0
          while i < n
            r = row[i &* 3].to_u32
            g = row[i &* 3 &+ 1].to_u32
            b = row[i &* 3 &+ 2].to_u32
            out32[i] = 0xFF000000_u32 | (b << 16) | (g << 8) | r
            i += 1
          end
        end
      end

      private def row_rgb16(row : Pointer(UInt8), d : Pointer(UInt8),
                            n : Int32) : Nil
        trns = @trns_rgb
        out32 = d.as(Pointer(UInt32))
        i = 0
        while i < n
          s = i &* 6
          r = row[s].to_u32
          g = row[s &+ 2].to_u32
          b = row[s &+ 4].to_u32
          if trns && ((r << 8) | row[s &+ 1]) == trns[0] &&
             ((g << 8) | row[s &+ 3]) == trns[1] &&
             ((b << 8) | row[s &+ 5]) == trns[2]
            out32[i] = (b << 16) | (g << 8) | r
          else
            out32[i] = 0xFF000000_u32 | (b << 16) | (g << 8) | r
          end
          i += 1
        end
      end

      private def row_pal8(row : Pointer(UInt8), d : Pointer(UInt8),
                           n : Int32) : Nil
        pal = @palette.to_unsafe
        trns = @trns_idx
        pal_size = @palette.size // 3
        out32 = d.as(Pointer(UInt32))
        if trns
          tp = trns.to_unsafe
          i = 0
          while i < n
            idx = row[i].to_i32 # Int32: idx * 3 overflows a byte past idx 85
            if idx >= pal_size
              raise DecodeError.new("png: palette index out of range")
            end
            p = idx &* 3
            out32[i] = (tp[idx].to_u32 << 24) | (pal[p &+ 2].to_u32 << 16) |
                       (pal[p &+ 1].to_u32 << 8) | pal[p].to_u32
            i += 1
          end
        else
          i = 0
          while i < n
            idx = row[i].to_i32 # Int32: idx * 3 overflows a byte past idx 85
            if idx >= pal_size
              raise DecodeError.new("png: palette index out of range")
            end
            p = idx &* 3
            out32[i] = 0xFF000000_u32 | (pal[p &+ 2].to_u32 << 16) |
                       (pal[p &+ 1].to_u32 << 8) | pal[p].to_u32
            i += 1
          end
        end
      end

      private def row_ga8(row : Pointer(UInt8), d : Pointer(UInt8),
                          n : Int32) : Nil
        out32 = d.as(Pointer(UInt32))
        i = 0
        while i < n
          g = row[i &* 2].to_u32
          a = row[i &* 2 &+ 1].to_u32
          out32[i] = (a << 24) | (g << 16) | (g << 8) | g
          i += 1
        end
      end

      private def row_ga16(row : Pointer(UInt8), d : Pointer(UInt8),
                           n : Int32) : Nil
        out32 = d.as(Pointer(UInt32))
        i = 0
        while i < n
          s = i &* 4
          g = row[s].to_u32
          a = row[s &+ 2].to_u32
          out32[i] = (a << 24) | (g << 16) | (g << 8) | g
          i += 1
        end
      end

      private def row_rgba8(row : Pointer(UInt8), d : Pointer(UInt8),
                            n : Int32) : Nil
        # Straight copy of already-RGBA8 samples.
        d.copy_from(row, n &* 4)
      end

      private def row_rgba16(row : Pointer(UInt8), d : Pointer(UInt8),
                             n : Int32) : Nil
        out32 = d.as(Pointer(UInt32))
        i = 0
        while i < n
          s = i &* 8
          r = row[s].to_u32
          g = row[s &+ 2].to_u32
          b = row[s &+ 4].to_u32
          a = row[s &+ 6].to_u32
          out32[i] = (a << 24) | (b << 16) | (g << 8) | r
          i += 1
        end
      end

      # Sub-byte depths (gray 1/2/4 and palette 1/2/4): unpack MSB-first.
      private def row_subbyte(row : Pointer(UInt8), d : Pointer(UInt8),
                              n : Int32, palette : Bool) : Nil
        depth = @bit_depth
        mask = (1 << depth) - 1
        scale = DEPTH_SCALE[depth]
        pal = @palette.to_unsafe
        trns = @trns_idx
        trns_gray = @trns_gray
        pal_size = @palette.size // 3
        out32 = d.as(Pointer(UInt32))
        i = 0
        while i < n
          bitpos = i &* depth
          v = (row[bitpos >> 3] >> (8 - depth - (bitpos & 7))) & mask
          if palette
            if v >= pal_size
              raise DecodeError.new("png: palette index out of range")
            end
            p = v &* 3
            out32[i] = (trns ? trns.not_nil![v].to_u32 << 24 : 0xFF000000_u32) |
                       (pal[p &+ 2].to_u32 << 16) | (pal[p &+ 1].to_u32 << 8) |
                       pal[p].to_u32
          else
            g = (v * scale).to_u32
            out32[i] = (trns_gray && v == (trns_gray & mask)) ? (g << 16) | (g << 8) | g : 0xFF000000_u32 | (g << 16) | (g << 8) | g
          end
          i += 1
        end
      end

      # Generic scattered-pixel path (Adam7). Mirrors the row loops.
      private def put_pixel(row : Pointer(UInt8), i : Int32,
                            d : Pointer(UInt8)) : Nil
        case @color_type
        in .gray?
          case @bit_depth
          when 8
            g = row[i]
            d[0] = g; d[1] = g; d[2] = g
            d[3] = (@trns_gray && g == @trns_gray) ? 0_u8 : 255_u8
          when 16
            hi = row[i &* 2]
            full = (row[i &* 2].to_i32 << 8) | row[i &* 2 &+ 1]
            d[0] = hi; d[1] = hi; d[2] = hi
            d[3] = (@trns_gray && full == @trns_gray) ? 0_u8 : 255_u8
          else
            depth = @bit_depth
            mask = (1 << depth) - 1
            bitpos = i &* depth
            v = (row[bitpos >> 3] >> (8 - depth - (bitpos & 7))) & mask
            g = (v * DEPTH_SCALE[depth]).to_u8
            d[0] = g; d[1] = g; d[2] = g
            d[3] = ((t = @trns_gray) && v == (t & mask)) ? 0_u8 : 255_u8
          end
        in .rgb?
          if @bit_depth == 16
            s = i &* 6
            r = row[s]; g = row[s &+ 2]; b = row[s &+ 4]
            d[0] = r; d[1] = g; d[2] = b
            if @trns_rgb
              fr = (r.to_i32 << 8) | row[s &+ 1]
              fg = (g.to_i32 << 8) | row[s &+ 3]
              fb = (b.to_i32 << 8) | row[s &+ 5]
              t = @trns_rgb.not_nil!
              d[3] = (fr == t[0] && fg == t[1] && fb == t[2]) ? 0_u8 : 255_u8
            else
              d[3] = 255_u8
            end
          else
            s = i &* 3
            r = row[s]; g = row[s &+ 1]; b = row[s &+ 2]
            d[0] = r; d[1] = g; d[2] = b
            if (t = @trns_rgb) && r == t[0] && g == t[1] && b == t[2]
              d[3] = 0_u8
            else
              d[3] = 255_u8
            end
          end
        in .indexed?
          if @bit_depth == 8
            v = row[i].to_i # Int32: v * 3 overflows a byte past idx 85
          else
            depth = @bit_depth
            mask = (1 << depth) - 1
            bitpos = i &* depth
            v = (row[bitpos >> 3] >> (8 - depth - (bitpos & 7))) & mask
          end
          pal = @palette
          raise DecodeError.new("png: palette index out of range") if v &* 3 >= pal.size
          p = v &* 3
          d[0] = pal[p]; d[1] = pal[p &+ 1]; d[2] = pal[p &+ 2]
          d[3] = (t = @trns_idx) ? t[v] : 255_u8
        in .gray_alpha?
          if @bit_depth == 16
            s = i &* 4
            g = row[s]
            d[0] = g; d[1] = g; d[2] = g; d[3] = row[s &+ 2]
          else
            g = row[i &* 2]
            d[0] = g; d[1] = g; d[2] = g; d[3] = row[i &* 2 &+ 1]
          end
        in .rgba?
          if @bit_depth == 16
            s = i &* 8
            d[0] = row[s]; d[1] = row[s &+ 2]; d[2] = row[s &+ 4]; d[3] = row[s &+ 6]
          else
            s = i &* 4
            d[0] = row[s]; d[1] = row[s &+ 1]; d[2] = row[s &+ 2]; d[3] = row[s &+ 3]
          end
        end
      end
    end
  end
end
