# Integer IDCT — port of zune-jpeg idct/scalar.rs (stb_image-derived
# AAN-style integer IDCT, two passes of 1-D with 12-bit scaling).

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
