# Colorspace conversion — port of zune-jpeg color_convert.rs +
# color_convert/scalar.rs + worker.color_convert. Output is always RGBA8.
#
# Hot path: row kernels operate on raw pointers (no bounds checks,
# no per-row Slice or temp-buffer allocation). `color_convert_rows`
# is the single entry point; it clamps the row count to the output
# buffer so the pointer kernels never write out of bounds, and the
# sample planes are padded to `padded_width` per row.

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

      # Convert `count` YCbCr samples into RGBA bytes; pointers must
      # cover `count` samples (in) and `count * 4` bytes (out).
      # Unrolled two samples per iteration (identical arithmetic; the
      # tail handles an odd `count`).
      def ycbcr_row(y : Pointer(Int16), cb : Pointer(Int16), cr : Pointer(Int16),
                    output : Pointer(UInt8), count : Int32) : Nil
        out32 = output.as(Pointer(UInt32))
        i = 0
        lim = count &- 1
        while i < lim
          cr_v = cr[i].to_i32 &- 128
          cb_v = cb[i].to_i32 &- 128
          cr_v1 = cr[i &+ 1].to_i32 &- 128
          cb_v1 = cb[i &+ 1].to_i32 &- 128

          y0 = y[i].to_i32 * Y_CF + YUV_RND
          y0_1 = y[i &+ 1].to_i32 * Y_CF + YUV_RND

          r = (y0 + cr_v * CR_CF) >> YUV_PREC
          g = (y0 + cr_v * C_G_CR_COEF_1 + cb_v * C_G_CB_COEF_2) >> YUV_PREC
          b = (y0 + cb_v * CB_CF) >> YUV_PREC
          out32[i] = 0xFF000000_u32 |
                     (clamp32(b).to_u32 << 16) |
                     (clamp32(g).to_u32 << 8) |
                     clamp32(r).to_u32

          r = (y0_1 + cr_v1 * CR_CF) >> YUV_PREC
          g = (y0_1 + cr_v1 * C_G_CR_COEF_1 + cb_v1 * C_G_CB_COEF_2) >> YUV_PREC
          b = (y0_1 + cb_v1 * CB_CF) >> YUV_PREC
          out32[i &+ 1] = 0xFF000000_u32 |
                          (clamp32(b).to_u32 << 16) |
                          (clamp32(g).to_u32 << 8) |
                          clamp32(r).to_u32
          i &+= 2
        end
        if i < count
          cr_v = cr[i].to_i32 &- 128
          cb_v = cb[i].to_i32 &- 128
          y0 = y[i].to_i32 * Y_CF + YUV_RND
          r = (y0 + cr_v * CR_CF) >> YUV_PREC
          g = (y0 + cr_v * C_G_CR_COEF_1 + cb_v * C_G_CB_COEF_2) >> YUV_PREC
          b = (y0 + cb_v * CB_CF) >> YUV_PREC
          out32[i] = 0xFF000000_u32 |
                     (clamp32(b).to_u32 << 16) |
                     (clamp32(g).to_u32 << 8) |
                     clamp32(r).to_u32
        end
      end

      # Convert `rows` sample rows (starting at row 0 of each plane in
      # `unprocessed`) into RGBA at `output[out_off, ...]`, removing the
      # `padded_width` → `width` padding. Extra rows beyond the output
      # buffer are dropped.
      def color_convert_rows(unprocessed : Array(Slice(Int16)),
                             input_colorspace : ColorSpace, output : Bytes,
                             out_off : Int32, rows : Int32,
                             width : Int32, padded_width : Int32) : Nil
        return if rows <= 0
        stride = width * 4
        return if out_off > output.size
        avail_rows = (output.size - out_off) // stride
        return if avail_rows <= 0
        rows = {rows, avail_rows}.min

        case input_colorspace
        in ColorSpace::Luma
          luma_rows(unprocessed, output, out_off, rows, width, padded_width)
        in ColorSpace::RGB
          rgb_rows(unprocessed, output, out_off, rows, width, padded_width)
        in ColorSpace::YCbCr
          ycbcr_rows(unprocessed, output, out_off, rows, width, padded_width)
        in ColorSpace::CMYK
          cmyk_rows(unprocessed, output, out_off, rows, width, padded_width)
        in ColorSpace::YCCK
          ycck_rows(unprocessed, output, out_off, rows, width, padded_width)
        end
      end

      # --- Per-colorspace row kernels --------------------------------

      private def luma_rows(comps : Array(Slice(Int16)), output : Bytes, out_off : Int32,
                            rows : Int32, width : Int32, padded_width : Int32) : Nil
        yp = comps[0].to_unsafe
        op = output.to_unsafe + out_off
        stride = width * 4
        rows.times do |row|
          y_row = yp + row * padded_width
          o_row = (op + row * stride).as(Pointer(UInt32))
          width.times do |i|
            v = clamp16(y_row[i]).to_u32
            o_row[i] = 0xFF000000_u32 | (v << 16) | (v << 8) | v
          end
        end
      end

      private def rgb_rows(comps : Array(Slice(Int16)), output : Bytes, out_off : Int32,
                           rows : Int32, width : Int32, padded_width : Int32) : Nil
        rp = comps[0].to_unsafe
        gp = comps[1].to_unsafe
        bp = comps[2].to_unsafe
        op = output.to_unsafe + out_off
        stride = width * 4
        rows.times do |row|
          base = row * padded_width
          r_row = rp + base
          g_row = gp + base
          b_row = bp + base
          o_row = op + row * stride
          width.times do |i|
            o = i * 4
            o_row[o] = clamp16(r_row[i])
            o_row[o + 1] = clamp16(g_row[i])
            o_row[o + 2] = clamp16(b_row[i])
            o_row[o + 3] = 255
          end
        end
      end

      private def ycbcr_rows(comps : Array(Slice(Int16)), output : Bytes, out_off : Int32,
                             rows : Int32, width : Int32, padded_width : Int32) : Nil
        yp = comps[0].to_unsafe
        cbp = comps[1].to_unsafe
        crp = comps[2].to_unsafe
        op = output.to_unsafe + out_off
        stride = width * 4
        rows.times do |row|
          base = row * padded_width
          ycbcr_row(yp + base, cbp + base, crp + base, op + row * stride, width)
        end
      end

      # Adobe CMYK stores inverted values: R = C*K/255 etc.
      private def cmyk_rows(comps : Array(Slice(Int16)), output : Bytes, out_off : Int32,
                            rows : Int32, width : Int32, padded_width : Int32) : Nil
        cp = comps[0].to_unsafe
        mp = comps[1].to_unsafe
        yp = comps[2].to_unsafe
        kp = comps[3].to_unsafe
        op = output.to_unsafe + out_off
        stride = width * 4
        rows.times do |row|
          base = row * padded_width
          c_row = cp + base
          m_row = mp + base
          y_row = yp + base
          k_row = kp + base
          o_row = op + row * stride
          width.times do |i|
            c = c_row[i].to_u8!
            m = m_row[i].to_u8!
            y = y_row[i].to_u8!
            k = k_row[i].to_u8!
            o = i * 4
            o_row[o] = blinn_8x8(c, k)
            o_row[o + 1] = blinn_8x8(m, k)
            o_row[o + 2] = blinn_8x8(y, k)
            o_row[o + 3] = 255
          end
        end
      end

      # YCCK: YCbCr convert the first three, then multiply by inverted K.
      private def ycck_rows(comps : Array(Slice(Int16)), output : Bytes, out_off : Int32,
                            rows : Int32, width : Int32, padded_width : Int32) : Nil
        ycbcr_rows(comps, output, out_off, rows, width, padded_width)
        kp = comps[3].to_unsafe
        op = output.to_unsafe + out_off
        stride = width * 4
        rows.times do |row|
          base = row * padded_width
          k_row = kp + base
          o_row = op + row * stride
          width.times do |i|
            k = k_row[i].to_u8!
            o = i * 4
            o_row[o] = blinn_8x8((255 - o_row[o]).to_u8!, k)
            o_row[o + 1] = blinn_8x8((255 - o_row[o + 1]).to_u8!, k)
            o_row[o + 2] = blinn_8x8((255 - o_row[o + 2]).to_u8!, k)
          end
        end
      end
    end
  end
end
