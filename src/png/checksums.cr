# CRC-32 (PNG chunks) and Adler-32 (zlib streams) — pointer-based scalar.
#
# CRC-32 uses the classic "slicing-by-8" layout (eight 256-entry
# tables, eight input bytes per iteration); Adler-32 processes 16 bytes
# per iteration with the deferred-modulo discipline (NMAX = 5552, per
# zlib) so the accumulators never leave UInt32 range.
module Images
  module PNG
    module Checksums
      CRC_TABLES = begin
        t0 = Array.new(256) do |n|
          c = n.to_u32
          8.times do
            c = (c & 1 == 1) ? (0xEDB88320_u32 ^ (c >> 1)) : (c >> 1)
          end
          c
        end
        tables = [t0]
        7.times do
          prev = tables.last
          tables << Array.new(256) { |n| t0[prev[n] & 0xFF] ^ (prev[n] >> 8) }
        end
        tables
      end

      # Running CRC-32: `crc32(b, crc32(a)) == crc32(a + b)`.
      def self.crc32(data : Bytes, crc : UInt32 = 0_u32) : UInt32
        c = crc ^ 0xFFFF_FFFF_u32
        t = CRC_TABLES
        t0 = t[0].to_unsafe
        t1 = t[1].to_unsafe
        t2 = t[2].to_unsafe
        t3 = t[3].to_unsafe
        t4 = t[4].to_unsafe
        t5 = t[5].to_unsafe
        t6 = t[6].to_unsafe
        t7 = t[7].to_unsafe
        p = data.to_unsafe
        n = data.size
        # 8 bytes per iteration.
        while n >= 8
          c ^= (p[0].to_u32 | (p[1].to_u32 << 8) | (p[2].to_u32 << 16) |
                (p[3].to_u32 << 24))
          c = t7[c & 0xFF] ^
              t6[(c >> 8) & 0xFF] ^
              t5[(c >> 16) & 0xFF] ^
              t4[(c >> 24) & 0xFF] ^
              t3[p[4]] ^ t2[p[5]] ^ t1[p[6]] ^ t0[p[7]]
          p += 8
          n &-= 8
        end
        while n > 0
          c = t0[(c ^ p[0]) & 0xFF] ^ (c >> 8)
          p += 1
          n &-= 1
        end
        c ^ 0xFFFF_FFFF_u32
      end

      NMAX = 5552

      # Adler-32 with deferred modulo. The naive loop is a serial
      # a->b dependency chain (~1 cycle/byte); splitting each block
      # into 4 contiguous segments processed on independent (a, b)
      # chains gives 4x the ILP. Chains merge once per block via the
      # prefix-sum identity
      #   b += N*a0 + sum_l (m_l*S_<l + Q_l)
      # where S_<l is the byte sum of the segments before lane l and
      # Q_l is the lane's accumulated prefix-sum total (its b register).
      # The merge runs in UInt64: individual terms reach ~1.5e9 and
      # their sum overflows UInt32.
      def self.adler32(data : Bytes) : UInt32
        a0 = 1_u32
        b0 = 0_u32
        p = data.to_unsafe
        n = data.size
        while n > 0
          block = n < NMAX ? n : NMAX
          n &-= block
          m = block // 4
          tail = block &- m &* 4

          a1 = b1 = a2 = b2 = a3 = b3 = a4 = b4 = 0_u32
          p2 = p + m
          p3 = p2 + m
          p4 = p3 + m
          i = 0
          while i < m
            a1 &+= p[i];  b1 &+= a1
            a2 &+= p2[i]; b2 &+= a2
            a3 &+= p3[i]; b3 &+= a3
            a4 &+= p4[i]; b4 &+= a4
            i &+= 1
          end
          j = m
          while j < m + tail
            a4 &+= p4[j]
            b4 &+= a4
            j &+= 1
          end

          s1 = a1
          s12 = s1 &+ a2
          s123 = s12 &+ a3
          b0 = (b0.to_u64 &+ block.to_u64 &* a0 &+
                m.to_u64 &* s1 &+ m.to_u64 &* s12 &+
                (m &+ tail).to_u64 &* s123 &+
                b1.to_u64 &+ b2.to_u64 &+ b3.to_u64 &+ b4.to_u64).to_u32 % 65521
          a0 = (a0 &+ s123 &+ a4) % 65521
          p += block
        end
        (b0 << 16) | a0
      end
    end
  end
end
