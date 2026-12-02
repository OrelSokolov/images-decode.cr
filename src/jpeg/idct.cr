# Integer IDCT — port of zune-jpeg idct/scalar.rs (stb_image-derived
# AAN-style integer IDCT, two passes of 1-D with 12-bit scaling), plus
# reduced-size IDCTs (libjpeg jidctred.c) for DCT-domain scaled
# decoding: the IDCT outputs 4x4/2x2/1x1 samples per block directly.

module Images
  module JPEG
    SCALE_BITS = 512 + 65536 + (128 << 17)

    module IDCT
      extend self

      # Dequantize+IDCT one 8x8 block: `in_vector` (64 i32 coefficients,
      # already dequantized) → 8 rows of 8 i16 pixels written into
      # `out_vector` at `stride` intervals. `has_ac` tells whether any
      # AC coefficient is non-zero (callers know from decoding); when
      # false the block is a constant DC-only block.
      def idct_int(in_vector : Slice(Int32), out_vector : Pointer(Int16),
                   stride : Int32, has_ac : Bool) : Nil
        pos = 0

        # Accelerate the common all-zero-AC case: a constant block,
        # written as paired Int32 stores (4 per row instead of 8 i16).
        unless has_ac
          coeff = ((in_vector.unsafe_fetch(0) >> 3) + 128).clamp(0, 255).to_i16
          pair = (coeff.to_i32 << 16) | (coeff.to_i32 & 0xFFFF)
          8.times do
            row = (out_vector + pos).as(Pointer(Int32))
            row[0] = pair
            row[1] = pair
            row[2] = pair
            row[3] = pair
            pos += stride
          end
          return
        end

        # Pass 1: process columns from in_vector, store back into in_vector.
        8.times do |ptr|
          p2 = in_vector.unsafe_fetch(ptr + 16)
          p3 = in_vector.unsafe_fetch(ptr + 48)

          p1 = (p2 &+ p3) &* 2217

          t2 = p1 &+ p3 &* -7567
          t3 = p1 &+ p2 &* 3135

          p2 = in_vector.unsafe_fetch(ptr)
          p3 = in_vector.unsafe_fetch(32 + ptr)
          t0 = fsh(p2 &+ p3)
          t1 = fsh(p2 &- p3)

          x0 = t0 &+ t3 &+ 512
          x3 = t0 &- t3 &+ 512
          x1 = t1 &+ t2 &+ 512
          x2 = t1 &- t2 &+ 512

          # odd part
          t0 = in_vector.unsafe_fetch(ptr + 56)
          t1 = in_vector.unsafe_fetch(ptr + 40)
          t2 = in_vector.unsafe_fetch(ptr + 24)
          t3 = in_vector.unsafe_fetch(ptr + 8)

          p3 = t0 &+ t2
          p4 = t1 &+ t3
          p1 = t0 &+ t3
          p2 = t1 &+ t2
          p5 = (p3 &+ p4) &* 4816

          t0 = t0 &* 1223
          t1 = t1 &* 8410
          t2 = t2 &* 12586
          t3 = t3 &* 6149

          p1 = p5 &+ p1 &* -3685
          p2 = p5 &+ p2 &* -10497
          p3 = p3 &* -8034
          p4 = p4 &* -1597

          t3 = t3 &+ p1 &+ p4
          t2 = t2 &+ p2 &+ p3
          t1 = t1 &+ p2 &+ p4
          t0 = t0 &+ p1 &+ p3

          # constants scaled things up by 1<<12; bring them back down,
          # but keep 2 extra bits of precision.
          in_vector.unsafe_put(ptr, (x0 &+ t3) >> 10)
          in_vector.unsafe_put(ptr + 8, (x1 &+ t2) >> 10)
          in_vector.unsafe_put(ptr + 16, (x2 &+ t1) >> 10)
          in_vector.unsafe_put(ptr + 24, (x3 &+ t0) >> 10)
          in_vector.unsafe_put(ptr + 32, (x3 &- t0) >> 10)
          in_vector.unsafe_put(ptr + 40, (x2 &- t1) >> 10)
          in_vector.unsafe_put(ptr + 48, (x1 &- t2) >> 10)
          in_vector.unsafe_put(ptr + 56, (x0 &- t3) >> 10)
        end

        # Pass 2: process rows from in_vector, store into out_vector.
        i = 0
        while i < 64
          # Even part.
          p2 = in_vector.unsafe_fetch(i + 2)
          p3 = in_vector.unsafe_fetch(i + 6)

          p1 = (p2 &+ p3) &* 2217
          t2 = p1 &+ p3 &* -7567
          t3 = p1 &+ p2 &* 3135

          p2 = in_vector.unsafe_fetch(i)
          p3 = in_vector.unsafe_fetch(i + 4)

          t0 = fsh(p2 &+ p3)
          t1 = fsh(p2 &- p3)

          # Constants scaled up by 1<<12, plus 1<<2 from the first loop,
          # plus horizontal and vertical each scale by sqrt(8) — 1<<17
          # total to remove; round by adding 0.5 * 1<<17 (=65536), plus
          # 128 to encode -128..127 as 0..255 before the shift.
          x0 = t0 &+ t3 &+ SCALE_BITS
          x3 = t0 &- t3 &+ SCALE_BITS
          x1 = t1 &+ t2 &+ SCALE_BITS
          x2 = t1 &- t2 &+ SCALE_BITS

          # odd part
          t0 = in_vector.unsafe_fetch(i + 7)
          t1 = in_vector.unsafe_fetch(i + 5)
          t2 = in_vector.unsafe_fetch(i + 3)
          t3 = in_vector.unsafe_fetch(i + 1)

          p3 = t0 &+ t2
          p4 = t1 &+ t3
          p1 = t0 &+ t3
          p2 = t1 &+ t2
          p5 = (p3 &+ p4) &* 4816

          t0 = t0 &* 1223
          t1 = t1 &* 8410
          t2 = t2 &* 12586
          t3 = t3 &* 6149

          p1 = p5 &+ p1 &* -3685
          p2 = p5 &+ p2 &* -10497
          p3 = p3 &* -8034
          p4 = p4 &* -1597

          t3 = t3 &+ p1 &+ p4
          t2 = t2 &+ p2 &+ p3
          t1 = t1 &+ p2 &+ p4
          t0 = t0 &+ p1 &+ p3

          out_pos = pos
          out_vector[out_pos + 0] = clamp((x0 &+ t3) >> 17)
          out_vector[out_pos + 1] = clamp((x1 &+ t2) >> 17)
          out_vector[out_pos + 2] = clamp((x2 &+ t1) >> 17)
          out_vector[out_pos + 3] = clamp((x3 &+ t0) >> 17)
          out_vector[out_pos + 4] = clamp((x3 &- t0) >> 17)
          out_vector[out_pos + 5] = clamp((x2 &- t1) >> 17)
          out_vector[out_pos + 6] = clamp((x1 &- t2) >> 17)
          out_vector[out_pos + 7] = clamp((x0 &- t3) >> 17)

          i += 8
          pos += stride
        end
      end

      # --- Reduced-size IDCTs (DCT-domain scaling) -------------------
      #
      # Port of libjpeg jidctred.c (LL&M butterflies with 13-bit
      # constants, CONST_BITS=13, PASS1_BITS=2): the IDCT emits
      # N×N samples per block directly from the 64 dequantized
      # coefficients. The 8→4 step produces the averages of output
      # pairs (p, p+4) — frequency 4 cancels, so column/row 4 is
      # skipped; the 8→2 step produces averages of (p, p+2, p+4, p+6)
      # — frequencies 2, 4, 6 cancel; 1x1 is the block average, DC/8.
      # Scaling divides the decode cost per block roughly by N.

      # Dispatch on the per-block output edge length (8 = full IDCT).
      def idct_block(n : Int32, in_vector : Slice(Int32),
                     out_vector : Pointer(Int16), stride : Int32,
                     has_ac : Bool) : Nil
        case n
        when 4 then idct_4x4(in_vector, out_vector, stride, has_ac)
        when 2 then idct_2x2(in_vector, out_vector, stride, has_ac)
        when 1 then idct_1x1(in_vector, out_vector)
        else        idct_int(in_vector, out_vector, stride, has_ac)
        end
      end

      # libjpeg DESCALE: rounding right shift.
      @[AlwaysInline]
      private def descale(x : Int32, n : Int32) : Int32
        (x &+ (1 << (n - 1))) >> n
      end

      # DC-only block: every output sample is the block average DC/8
      # (all AC terms integrate to zero), level-shifted by 128.
      @[AlwaysInline]
      private def fill_dc(in_vector : Slice(Int32), out_vector : Pointer(Int16),
                          stride : Int32, n : Int32) : Nil
        v = clamp(((in_vector.unsafe_fetch(0) &+ 4) >> 3) &+ 128)
        pos = 0
        n.times do
          n.times { |i| out_vector[pos + i] = v }
          pos += stride
        end
      end

      # 4x4 output: pass 1 runs 8→4 steps on the columns (skip
      # column 4), pass 2 on the rows. Pass 1 stores its workspace
      # in place into rows 0..3 of the input; the columns it skips
      # are exactly the ones pass 2 never reads.
      private def idct_4x4(in_vector : Slice(Int32), out_vector : Pointer(Int16),
                           stride : Int32, has_ac : Bool) : Nil
        return fill_dc(in_vector, out_vector, stride, 4) unless has_ac

        # Pass 1: columns, in place into rows 0..3.
        col = 0
        while col < 8
          unless col == 4
            c0 = in_vector.unsafe_fetch(col)
            c1 = in_vector.unsafe_fetch(col + 8)
            c2 = in_vector.unsafe_fetch(col + 16)
            c3 = in_vector.unsafe_fetch(col + 24)
            c5 = in_vector.unsafe_fetch(col + 40)
            c6 = in_vector.unsafe_fetch(col + 48)
            c7 = in_vector.unsafe_fetch(col + 56)

            if c1 == 0 && c2 == 0 && c3 == 0 && c5 == 0 && c6 == 0 && c7 == 0
              # AC terms all zero; column 4 need not be examined.
              dcval = c0 << 2
              in_vector.unsafe_put(col, dcval)
              in_vector.unsafe_put(col + 8, dcval)
              in_vector.unsafe_put(col + 16, dcval)
              in_vector.unsafe_put(col + 24, dcval)
            else
              # Even part: DC plus the frequency-2/6 average terms.
              tmp0 = c0 << 14
              tmp2 = c2 &* 15137 &+ c6 &* -6270
              tmp10 = tmp0 &+ tmp2
              tmp12 = tmp0 &- tmp2

              # Odd part: frequencies 1, 3, 5, 7.
              t0 = c7 &* -1730 &+ c5 &* 11893 &+ c3 &* -17799 &+ c1 &* 8697
              t2 = c7 &* -4176 &+ c5 &* -4926 &+ c3 &* 7373 &+ c1 &* 20995

              in_vector.unsafe_put(col, descale(tmp10 &+ t2, 12))
              in_vector.unsafe_put(col + 24, descale(tmp10 &- t2, 12))
              in_vector.unsafe_put(col + 8, descale(tmp12 &+ t0, 12))
              in_vector.unsafe_put(col + 16, descale(tmp12 &- t0, 12))
            end
          end
          col += 1
        end

        # Pass 2: 4 rows → 4 outputs each.
        pos = 0
        base = 0
        4.times do
          w0 = in_vector.unsafe_fetch(base)
          w1 = in_vector.unsafe_fetch(base + 1)
          w2 = in_vector.unsafe_fetch(base + 2)
          w3 = in_vector.unsafe_fetch(base + 3)
          w5 = in_vector.unsafe_fetch(base + 5)
          w6 = in_vector.unsafe_fetch(base + 6)
          w7 = in_vector.unsafe_fetch(base + 7)

          if w1 == 0 && w2 == 0 && w3 == 0 && w5 == 0 && w6 == 0 && w7 == 0
            v = clamp(descale(w0, 5) &+ 128)
            out_vector[pos] = v
            out_vector[pos + 1] = v
            out_vector[pos + 2] = v
            out_vector[pos + 3] = v
          else
            tmp0 = w0 << 14
            tmp2 = w2 &* 15137 &+ w6 &* -6270
            tmp10 = tmp0 &+ tmp2
            tmp12 = tmp0 &- tmp2

            t0 = w7 &* -1730 &+ w5 &* 11893 &+ w3 &* -17799 &+ w1 &* 8697
            t2 = w7 &* -4176 &+ w5 &* -4926 &+ w3 &* 7373 &+ w1 &* 20995

            out_vector[pos] = clamp(descale(tmp10 &+ t2, 19) &+ 128)
            out_vector[pos + 3] = clamp(descale(tmp10 &- t2, 19) &+ 128)
            out_vector[pos + 1] = clamp(descale(tmp12 &+ t0, 19) &+ 128)
            out_vector[pos + 2] = clamp(descale(tmp12 &- t0, 19) &+ 128)
          end

          pos += stride
          base += 8
        end
      end

      # 2x2 output: pass 1 on columns 0, 1, 3, 5, 7 (2, 4, 6 cancel
      # in four-wide averages), pass 2 on 2 rows.
      private def idct_2x2_col(in_vector : Slice(Int32), col : Int32) : Nil
        c0 = in_vector.unsafe_fetch(col)
        c1 = in_vector.unsafe_fetch(col + 8)
        c3 = in_vector.unsafe_fetch(col + 24)
        c5 = in_vector.unsafe_fetch(col + 40)
        c7 = in_vector.unsafe_fetch(col + 56)

        if c1 == 0 && c3 == 0 && c5 == 0 && c7 == 0
          # AC terms all zero; terms 2, 4, 6 need not be examined.
          dcval = c0 << 2
          in_vector.unsafe_put(col, dcval)
          in_vector.unsafe_put(col + 8, dcval)
        else
          tmp10 = c0 << 15

          t0 = c7 &* -5906 &+ c5 &* 6967 &+ c3 &* -10426 &+ c1 &* 29692

          in_vector.unsafe_put(col, descale(tmp10 &+ t0, 13))
          in_vector.unsafe_put(col + 8, descale(tmp10 &- t0, 13))
        end
      end

      private def idct_2x2(in_vector : Slice(Int32), out_vector : Pointer(Int16),
                           stride : Int32, has_ac : Bool) : Nil
        return fill_dc(in_vector, out_vector, stride, 2) unless has_ac

        # Pass 1: columns, in place into rows 0..1.
        idct_2x2_col(in_vector, 0)
        idct_2x2_col(in_vector, 1)
        idct_2x2_col(in_vector, 3)
        idct_2x2_col(in_vector, 5)
        idct_2x2_col(in_vector, 7)

        # Pass 2: 2 rows → 2 outputs each.
        pos = 0
        base = 0
        2.times do
          w0 = in_vector.unsafe_fetch(base)
          w1 = in_vector.unsafe_fetch(base + 1)
          w3 = in_vector.unsafe_fetch(base + 3)
          w5 = in_vector.unsafe_fetch(base + 5)
          w7 = in_vector.unsafe_fetch(base + 7)

          if w1 == 0 && w3 == 0 && w5 == 0 && w7 == 0
            v = clamp(descale(w0, 5) &+ 128)
            out_vector[pos] = v
            out_vector[pos + 1] = v
          else
            tmp10 = w0 << 15
            t0 = w7 &* -5906 &+ w5 &* 6967 &+ w3 &* -10426 &+ w1 &* 29692

            out_vector[pos] = clamp(descale(tmp10 &+ t0, 20) &+ 128)
            out_vector[pos + 1] = clamp(descale(tmp10 &- t0, 20) &+ 128)
          end

          pos += stride
          base += 8
        end
      end

      # 1x1 output: the block average, one eighth of the DC. AC
      # coefficients cannot change it, so there is no AC path at all.
      private def idct_1x1(in_vector : Slice(Int32), out_vector : Pointer(Int16)) : Nil
        out_vector[0] = clamp(((in_vector.unsafe_fetch(0) &+ 4) >> 3) &+ 128)
      end

      @[AlwaysInline]
      private def fsh(x : Int32) : Int32
        x << 12
      end

      @[AlwaysInline]
      private def clamp(a : Int32) : Int16
        a.clamp(0, 255).to_i16
      end
    end
  end
end
