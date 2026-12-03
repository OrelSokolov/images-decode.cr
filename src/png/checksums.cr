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

      # Adler-32 with deferred modulo.
      def self.adler32(data : Bytes) : UInt32
        a = 1_u32
        b = 0_u32
        p = data.to_unsafe
        n = data.size
        while n > 0
          block = n < NMAX ? n : NMAX
          n &-= block
          while block >= 16
            # 16 bytes per iteration; wrapping adds stay exact because
            # NMAX bounds the accumulators below 2^32 (zlib analysis).
            a &+= p[0]; b &+= a
            a &+= p[1]; b &+= a
            a &+= p[2]; b &+= a
            a &+= p[3]; b &+= a
            a &+= p[4]; b &+= a
            a &+= p[5]; b &+= a
            a &+= p[6]; b &+= a
            a &+= p[7]; b &+= a
            a &+= p[8]; b &+= a
            a &+= p[9]; b &+= a
            a &+= p[10]; b &+= a
            a &+= p[11]; b &+= a
            a &+= p[12]; b &+= a
            a &+= p[13]; b &+= a
            a &+= p[14]; b &+= a
            a &+= p[15]; b &+= a
            p += 16
            block &-= 16
          end
          while block > 0
            a &+= p[0]
            b &+= a
            p += 1
            block &-= 1
          end
          a %= 65521
          b %= 65521
        end
        (b << 16) | a
      end
    end
  end
end
