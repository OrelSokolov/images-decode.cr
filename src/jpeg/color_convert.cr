# Colorspace conversion — port of zune-jpeg color_convert.rs +
# color_convert/scalar.rs + worker.color_convert. Output is always RGBA8.

module Images
  module JPEG
    module ColorConvert
      extend self

      @[AlwaysInline]
      private def clamp16(a : Int16) : UInt8
        a.clamp(0, 255).to_u8
      end

      @[AlwaysInline]
      private def clamp32(a : Int32) : UInt8
        a.clamp(0, 255).to_u8
      end

      # fast 0..255 * 0..255 => 0..255 rounded multiplication (from stb).
      @[AlwaysInline]
      private def blinn_8x8(in_val : UInt8, y : UInt8) : UInt8
        t = in_val.to_i32 * y.to_i32 + 128
        ((t + (t >> 8)) >> 8).to_u8
      end

      # Bt.601 full-range inverse coefficients, 14-bit precision (MPFR),
      # matching zune-jpeg 0.4.21 scalar conversion.
      Y_CF = 16384
      CR_CF = 22970
      CB_CF = 29032
      C_G_CR_COEF_1 = -11700
      C_G_CB_COEF_2 = -5638
      YUV_PREC = 14
      YUV_RND = (1 << (YUV_PREC - 1)) - 1

      # Convert 16 YCbCr samples into 64 RGBA bytes at `offset`;
      # returns the offset after the written bytes.
      @[AlwaysInline]
      def ycbcr_to_rgba_inner_16(y : Slice(Int16), cb : Slice(Int16), cr : Slice(Int16),
                                 output : Bytes, offset : Int32) : Int32
        16.times do |i|
          cr_v = cr[i].to_i32 &- 128
          cb_v = cb[i].to_i32 &- 128

          y0 = y[i].to_i32 * Y_CF + YUV_RND

          r = (y0 + cr_v * CR_CF) >> YUV_PREC
          g = (y0 + cr_v * C_G_CR_COEF_1 + cb_v * C_G_CB_COEF_2) >> YUV_PREC
          b = (y0 + cb_v * CB_CF) >> YUV_PREC

          o = offset + i * 4
          output[o] = clamp32(r)
          output[o + 1] = clamp32(g)
          output[o + 2] = clamp32(b)
          output[o + 3] = 255
        end
        offset + 64
      end

      # Grayscale → RGBA rows, removing padding.
      def luma_to_rgba(y : Slice(Int16), width : Int32, padded_width : Int32, output : Bytes) : Nil
        row = 0
        while row * padded_width < y.size
          y_row = y[row * padded_width, padded_width]
          out_row = output[row * width * 4, width * 4]
          width.times do |i|
            v = clamp16(y_row[i])
            o = i * 4
            out_row[o] = v
            out_row[o + 1] = v
            out_row[o + 2] = v
            out_row[o + 3] = 255
          end
          row += 1
        end
      end

      # RGB (3 components, no colorspace transform) → RGBA rows.
      def rgb_to_rgba(comps : Array(Slice(Int16)), width : Int32, padded_width : Int32,
                      output : Bytes) : Nil
        rows = output.size // (width * 4)
        rows.times do |row|
          r_row = comps[0][row * padded_width, padded_width]
          g_row = comps[1][row * padded_width, padded_width]
          b_row = comps[2][row * padded_width, padded_width]
          out_row = output[row * width * 4, width * 4]
          width.times do |i|
            o = i * 4
            out_row[o] = clamp16(r_row[i])
            out_row[o + 1] = clamp16(g_row[i])
            out_row[o + 2] = clamp16(b_row[i])
            out_row[o + 3] = 255
          end
        end
      end

      # Adobe CMYK stores inverted values: R = C*K/255 etc.
      def cmyk_to_rgba(comps : Array(Slice(Int16)), width : Int32, padded_width : Int32,
                       output : Bytes) : Nil
        rows = output.size // (width * 4)
        rows.times do |row|
          c_row = comps[0][row * padded_width, padded_width]
          m_row = comps[1][row * padded_width, padded_width]
          y_row = comps[2][row * padded_width, padded_width]
          k_row = comps[3][row * padded_width, padded_width]
          out_row = output[row * width * 4, width * 4]
          width.times do |i|
            c = c_row[i].to_u8!
            m = m_row[i].to_u8!
            y = y_row[i].to_u8!
            k = k_row[i].to_u8!
            o = i * 4
            out_row[o] = blinn_8x8(c, k)
            out_row[o + 1] = blinn_8x8(m, k)
            out_row[o + 2] = blinn_8x8(y, k)
            out_row[o + 3] = 255
          end
        end
      end

      # YCCK: YCbCr convert the first three, then multiply by inverted K.
      def ycck_to_rgba(comps : Array(Slice(Int16)), width : Int32, padded_width : Int32,
                       output : Bytes) : Nil
        color_convert_ycbcr(comps, width, padded_width, output)
        rows = output.size // (width * 4)
        rows.times do |row|
          k_row = comps[3][row * padded_width, padded_width]
          out_row = output[row * width * 4, width * 4]
          width.times do |i|
            k = k_row[i].to_u8!
            o = i * 4
            out_row[o] = blinn_8x8((255 - out_row[o]).to_u8!, k)
            out_row[o + 1] = blinn_8x8((255 - out_row[o + 1]).to_u8!, k)
            out_row[o + 2] = blinn_8x8((255 - out_row[o + 2]).to_u8!, k)
          end
        end
      end

      # Color convert one output row-set from three interleaved sample
      # planes (the hot path for YCbCr images).
      def color_convert_ycbcr(comps : Array(Slice(Int16)), width : Int32,
                              padded_width : Int32, output : Bytes) : Nil
        stride = width * 4
        temp = Bytes.new(64)
        row = 0
        while row * padded_width < comps[0].size && (row + 1) * stride <= output.size
          y_width = comps[0][row * padded_width, padded_width]
          cb_width = comps[1][row * padded_width, padded_width]
          cr_width = comps[2][row * padded_width, padded_width]
          out_row = output[row * stride, stride]

          if width < 16
            # Copy into 16-wide staging buffers, convert, then flush
            # the truncated result.
            y_out = Slice(Int16).new(16, 0)
            cb_out = Slice(Int16).new(16, 0)
            cr_out = Slice(Int16).new(16, 0)
            y_width.copy_to(y_out)
            cb_width.copy_to(cb_out)
            cr_width.copy_to(cr_out)
            ycbcr_to_rgba_inner_16(y_out, cb_out, cr_out, temp, 0)
            out_row[0, width * 4].copy_from(temp[0, width * 4])
            row += 1
            next
          end

          # Convert 16-pixel chunks.
          pos = 0
          out_pos = 0
          while pos + 16 <= width
            out_pos = ycbcr_to_rgba_inner_16(
              y_width[pos, 16], cb_width[pos, 16], cr_width[pos, 16],
              out_row, out_pos)
            pos += 16
          end

          # Trailing pixels < 16: re-convert the last 16 pixels and
          # overwrite (some values get converted twice, by design).
          if pos < width
            tail = width - 16
            temp_pos = ycbcr_to_rgba_inner_16(
              y_width[tail, 16], cb_width[tail, 16], cr_width[tail, 16],
              temp, 0)
            temp_pos # ignore, temp fully written
            out_row[tail * 4, (width - tail) * 4].copy_from(temp[0, (width - tail) * 4])
          end
          row += 1
        end
      end

      # Dispatch: unprocessed sample planes → RGBA output.
      def color_convert(unprocessed : Array(Slice(Int16)), input_colorspace : ColorSpace,
                        output : Bytes, width : Int32, padded_width : Int32) : Nil
        case input_colorspace
        in ColorSpace::Luma
          luma_to_rgba(unprocessed[0], width, padded_width, output)
        in ColorSpace::RGB
          rgb_to_rgba(unprocessed, width, padded_width, output)
        in ColorSpace::YCbCr
          color_convert_ycbcr(unprocessed, width, padded_width, output)
        in ColorSpace::CMYK
          cmyk_to_rgba(unprocessed, width, padded_width, output)
        in ColorSpace::YCCK
          ycck_to_rgba(unprocessed, width, padded_width, output)
        end
      end
    end
  end
end
