# DEFLATE (RFC 1951) decompressor — scalar, all-at-once.
#
# Techniques follow Wuffs/miniz (see reference/zune-jpeg for the same
# style of porting): a 64-bit bit accumulator refilled with 32-bit
# little-endian loads, canonical Huffman decoding through flat
# fast-lookup tables (peek 10 bits -> symbol + code length), and LZ77
# copies performed in 8-byte chunks on raw pointers. The whole stream
# is decompressed into one growable buffer ("all-at-once") so the fast
# inner loop is not throttled by per-row bounds — the same trick that
# makes Wuffs' PNG decoder outpace libpng.
module Images
  module PNG
    class Inflate
      FAST_BITS = 10
      FAST_SIZE = 1 << FAST_BITS
      FAST_MASK = FAST_SIZE - 1

      # Length/distance code tables (RFC 1951 §3.2.5). Array constants
      # (not Tuples) so the hot loop can index them through raw
      # pointers — runtime Tuple indexing compiles to a case dispatch.
      LEN_BASE   = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
      LEN_EXTRA  = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
      DIST_BASE  = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129,
                    193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
                    6145, 8193, 12289, 16385, 24577]
      DIST_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7,
                    8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
      # Order in which code-length code lengths are stored (RFC 1951 §3.2.7).
      CLEN_ORDER = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}

      # Canonical Huffman decoding table. Fast path: index by the next
      # FAST_BITS stream bits (bit-reversed codes); two small flat
      # tables (u8 length + i16 symbol, 1.5 KB total, L1-resident).
      # (A single packed `(len<<16)|sym` Int32 table was tried and is
      # measurably slower: the per-symbol shift/mask costs more than
      # the second L1 load.) Slow path: classic puff-style bit-by-bit.
      class Huffman
        getter counts : Slice(Int32)   # code length -> count (1..15)
        getter syms : Slice(Int16)     # symbols sorted by (length, symbol)
        getter fast_len : Slice(UInt8) # 0 = not decodable in the fast table
        getter fast_sym : Slice(Int16)

        def self.to_slice(a : Array)
          Slice.new(a.to_unsafe, a.size)
        end

        # Builds a table from code lengths (0 = unused). Raises on
        # over-subscribed codes. `strict` additionally rejects
        # incomplete codes (zlib allows incomplete distance trees).
        def initialize(lens : Slice(Int32), strict : Bool)
          counts = Array.new(16, 0)
          lens.each do |l|
            raise DecodeError.new("inflate: bad code length") if l < 0 || l > 15
            counts[l] += 1 if l > 0
          end
          left = 1
          1.upto(15) do |l|
            left <<= 1
            left -= counts[l]
            raise DecodeError.new("inflate: over-subscribed codes") if left < 0
          end
          if strict && left != 0 && counts[0] != lens.size
            raise DecodeError.new("inflate: incomplete codes")
          end

          @counts = Huffman.to_slice(counts)
          syms = Array(Int16).new(lens.size - counts[0], 0_i16)
          # Symbols in canonical order: by length, then by symbol value.
          offs = Array.new(16, 0)
          total = 0
          1.upto(15) do |l|
            offs[l] = total
            total += counts[l]
          end
          lens.each_with_index do |l, sym|
            if l > 0
              syms[offs[l]] = sym.to_i16
              offs[l] += 1
            end
          end
          @syms = Huffman.to_slice(syms)

          @fast_len = Slice(UInt8).new(FAST_SIZE, 0_u8)
          @fast_sym = Slice(Int16).new(FAST_SIZE, 0_i16)
          code = 0
          index = 0
          1.upto(15) do |len|
            counts[len].times do
              sym = syms[index]
              index += 1
              if len <= FAST_BITS
                # Store under the bit-reversed code: the peek value's
                # low `len` bits are the code in stream order, so the
                # entry repeats with stride 2^len across the table.
                rev = reverse_bits(code, len)
                stride = 1 << len
                i = rev
                (FAST_SIZE >> len).times do
                  @fast_len[i] = len.to_u8
                  @fast_sym[i] = sym
                  i += stride
                end
              end
              code += 1
            end
            code <<= 1
          end
        end

        private def reverse_bits(code : Int32, len : Int32) : Int32
          v = 0
          len.times do
            v = (v << 1) | (code & 1)
            code >>= 1
          end
          v
        end
      end

      @data : Bytes
      @pos : Int32
      @bits : UInt64 = 0
      @cnt : Int32 = 0
      @out : Bytes
      @out_pos : Int32 = 0
      @max_out : Int32
      @fixed_lit : Huffman? = nil
      @fixed_dist : Huffman? = nil

      def initialize(@data : Bytes, hint : Int32 = 0, @max_out : Int32 = Int32::MAX)
        @pos = 0
        cap = hint > 0 ? hint : {@data.size * 3, 64 * 1024}.max
        cap = {cap, 64 * 1024}.max
        # +300 slack: match copies may overshoot by up to 8 bytes
        # (Wuffs' "copy too much" trick), and the hot loop requests
        # 274 bytes of headroom up front — hint-sized streams never
        # trigger a (copying) buffer growth at the tail.
        @out = Bytes.new({cap + 300, 300}.max)
      end

      # Decompress the whole deflate stream in `data`.
      def self.inflate(data : Bytes, hint : Int32 = 0,
                       max_out : Int32 = Int32::MAX) : Bytes
        dec = new(data, hint, max_out)
        dec.run
      end

      def run : Bytes
        loop do
          bfinal = getbits(1)
          btype = getbits(2)
          case btype
          when 0 then stored_block
          when 1
            ensure_fixed
            block(@fixed_lit.not_nil!, @fixed_dist.not_nil!)
          when 2
            lit, dist = dynamic_tables
            block(lit, dist)
          else
            raise DecodeError.new("inflate: reserved block type")
          end
          break if bfinal == 1
        end
        @out[0, @out_pos]
      end

      # --- Bit reader ------------------------------------------------------

      @[AlwaysInline]
      private def refill : Nil
        # 32-bit loads while there is headroom in the accumulator.
        d = @data
        while @cnt <= 32 && @pos + 4 <= d.size
          p = d.to_unsafe + @pos
          u = p[0].to_u64 | (p[1].to_u64 << 8) | (p[2].to_u64 << 16) |
              (p[3].to_u64 << 24)
          @bits |= u << @cnt
          @cnt += 32
          @pos += 4
        end
        while @cnt <= 56 && @pos < d.size
          @bits |= d[@pos].to_u64 << @cnt
          @cnt += 8
          @pos += 1
        end
      end

      @[AlwaysInline]
      private def getbits(n : Int32) : Int32
        refill if @cnt < n
        mask = (1_u32 << n) - 1
        v = (@bits & mask).to_i32
        @bits >>= n
        @cnt -= n
        v
      end

      # --- Huffman decoding --------------------------------------------------

      @[AlwaysInline]
      private def decode_sym(h : Huffman) : Int32
        refill if @cnt < FAST_BITS
        fl = h.fast_len.to_unsafe
        v = (@bits & FAST_MASK).to_i32
        l = fl[v]
        if l != 0
          @bits >>= l
          @cnt -= l
          h.fast_sym.to_unsafe[v].to_i32
        else
          slow_decode(h)
        end
      end

      private def slow_decode(h : Huffman) : Int32
        code = 0
        first = 0
        index = 0
        counts = h.counts
        1.upto(15) do |len|
          code |= getbits(1)
          count = counts[len]
          if code - first < count
            return h.syms[index + (code - first)].to_i32
          end
          index += count
          first = (first + count) << 1
          code <<= 1
        end
        raise DecodeError.new("inflate: bad huffman code")
      end

      # --- Output buffer ---------------------------------------------------

      @[AlwaysInline]
      private def ensure_out(n : Int32) : Nil
        if @out_pos + n > @out.size
          grow(@out_pos + n)
        end
      end

      private def grow(need : Int32) : Nil
        # Clamp the doubling to the max_out contract. The 300-byte
        # margin covers the hot loop's uniform 274-byte headroom
        # request near the stream tail (max match + overshoot);
        # overrun streams are still bounded and rejected by the
        # exact-size check in the PNG driver.
        limit = @max_out &+ 300
        cap = {need, {@out.size * 2, limit}.min}.max
        raise DecodeError.new("inflate: output exceeds limit") if cap > limit
        buf = Bytes.new(cap + 16)
        buf.copy_from(@out.to_unsafe, @out_pos)
        @out = buf
      end

      # --- Blocks ------------------------------------------------------------

      private def stored_block : Nil
        # Byte-align: skip to the next byte boundary, then unread the
        # buffered whole bytes and read LEN/NLEN directly.
        skip = @cnt & 7
        @bits >>= skip
        @cnt -= skip
        @pos -= @cnt // 8
        @bits = 0
        @cnt = 0
        raise DecodeError.new("inflate: truncated stored block") if @pos + 4 > @data.size
        len = @data[@pos].to_i32 | (@data[@pos + 1].to_i32 << 8)
        nlen = @data[@pos + 2].to_i32 | (@data[@pos + 3].to_i32 << 8)
        raise DecodeError.new("inflate: stored length check") if len ^ 0xFFFF != nlen
        @pos += 4
        raise DecodeError.new("inflate: truncated stored data") if @pos + len > @data.size
        ensure_out(len)
        dst_ptr = @out.to_unsafe + @out_pos
        dst_ptr.copy_from(@data.to_unsafe + @pos, len)
        @out_pos += len
        @pos += len
      end

      private def ensure_fixed : Nil
        return if @fixed_lit
        lit = Array.new(288, 0)
        288.times do |i|
          lit[i] = i < 144 ? 8 : (i < 256 ? 9 : (i < 280 ? 7 : 8))
        end
        dist = Array.new(30, 5) # symbols 0..29
        @fixed_lit = Huffman.new(Huffman.to_slice(lit), true)
        @fixed_dist = Huffman.new(Huffman.to_slice(dist), false)
      end

      private def dynamic_tables : {Huffman, Huffman}
        hlit = getbits(5) + 257
        hdist = getbits(5) + 1
        hclen = getbits(4) + 4
        raise DecodeError.new("inflate: too many symbols") if hlit > 286 || hdist > 30

        clen = Array.new(19, 0)
        hclen.times do |i|
          clen[CLEN_ORDER[i]] = getbits(3)
        end
        clen_h = Huffman.new(Huffman.to_slice(clen), true)

        lens = Array.new(hlit + hdist, 0)
        i = 0
        while i < hlit + hdist
          sym = decode_sym(clen_h)
          case sym
          when 0...16
            lens[i] = sym
            i += 1
          when 16
            raise DecodeError.new("inflate: repeat with no prev") if i == 0
            prev = lens[i - 1]
            (getbits(2) + 3).times do
              raise DecodeError.new("inflate: too many lengths") if i >= lens.size
              lens[i] = prev
              i += 1
            end
          when 17
            (getbits(3) + 3).times do
              raise DecodeError.new("inflate: too many lengths") if i >= lens.size
              lens[i] = 0
              i += 1
            end
          when 18
            (getbits(7) + 11).times do
              raise DecodeError.new("inflate: too many lengths") if i >= lens.size
              lens[i] = 0
              i += 1
            end
          else
            raise DecodeError.new("inflate: bad code-length symbol")
          end
        end
        if lens[256] == 0
          raise DecodeError.new("inflate: missing end-of-block code")
        end

        lit = Huffman.new(Huffman.to_slice(lens[0, hlit]), true)
        dist = Huffman.new(Huffman.to_slice(lens[hlit, hdist]), false)
        {lit, dist}
      end

      # The hot decoding loop. Everything that changes per symbol
      # (bit accumulator, input position, output position, table
      # pointers) is held in local variables so the compiler keeps it
      # in registers; the instance variables are only synced at block
      # boundaries and on the rare slow/grow paths.
      private def block(lit : Huffman, dist : Huffman) : Nil
        d = @data
        dp = d.to_unsafe
        d_size = d.size
        # Precomputed limits keep overflow-check-free comparisons in the
        # hot loop (pos <= d_limit4 ⇔ pos + 4 <= d_size).
        d_limit4 = d_size &- 4
        d_limit1 = d_size &- 1

        fl = lit.fast_len.to_unsafe
        fs = lit.fast_sym.to_unsafe
        fd = dist.fast_len.to_unsafe
        fds = dist.fast_sym.to_unsafe

        # Length/distance base+extra tables through raw pointers.
        len_base = LEN_BASE.to_unsafe
        len_extra = LEN_EXTRA.to_unsafe
        dist_base = DIST_BASE.to_unsafe
        dist_extra = DIST_EXTRA.to_unsafe

        out_ptr = @out.to_unsafe
        out_cap = @out.size
        out_limit = out_cap &- 274 # room for a max match + overshoot
        bits = @bits
        cnt = @cnt
        pos = @pos
        out_pos = @out_pos

        loop do
          # Refill: 32-bit loads while there is accumulator headroom.
          if pos <= d_limit4
            while cnt <= 32 && pos <= d_limit4
              p = dp + pos
              u = p[0].to_u64 | (p[1].to_u64 << 8) | (p[2].to_u64 << 16) |
                  (p[3].to_u64 << 24)
              bits |= u << cnt
              cnt &+= 32
              pos &+= 4
            end
          else
            while cnt <= 56 && pos < d_size
              bits |= dp[pos].to_u64 << cnt
              cnt &+= 8
              pos &+= 1
            end
          end
          raise DecodeError.new("inflate: truncated stream") if cnt <= 0 && pos >= d_size

          # Room for one literal or a maximum-size match (258 + the
          # 8-byte copy overshoot) before the next capacity check.
          if out_pos > out_limit
            @pos = pos
            @bits = bits
            @cnt = cnt
            @out_pos = out_pos
            grow(out_pos &+ 274)
            out_ptr = @out.to_unsafe
            out_cap = @out.size
            out_limit = out_cap &- 274
          end

          # Literal/length symbol.
          v = (bits & FAST_MASK).to_i32
          l = fl[v]
          if l != 0
            bits >>= l
            cnt &-= l
            sym = fs[v].to_i32
          else
            @pos = pos
            @bits = bits
            @cnt = cnt
            sym = slow_decode(lit)
            pos = @pos
            bits = @bits
            cnt = @cnt
          end

          if sym < 256
            out_ptr[out_pos] = sym.to_u8
            out_pos &+= 1
            next
          elsif sym == 256
            break
          end

          raise DecodeError.new("inflate: bad length symbol") if sym > 285
          li = sym &- 257
          len = len_base[li]
          extra = len_extra[li]
          if extra > 0
            mask = (1_u32 << extra) - 1
            len &+= (bits & mask).to_i32
            bits >>= extra
            cnt &-= extra
          end

          # Distance symbol (needs a top-up for long codes + extras).
          if cnt < 28 && pos < d_size
            if pos <= d_limit4
              while cnt <= 32 && pos <= d_limit4
                p = dp + pos
                u = p[0].to_u64 | (p[1].to_u64 << 8) | (p[2].to_u64 << 16) |
                    (p[3].to_u64 << 24)
                bits |= u << cnt
                cnt &+= 32
                pos &+= 4
              end
            else
              while cnt <= 56 && pos < d_size
                bits |= dp[pos].to_u64 << cnt
                cnt &+= 8
                pos &+= 1
              end
            end
          end

          v = (bits & FAST_MASK).to_i32
          l = fd[v]
          if l != 0
            bits >>= l
            cnt &-= l
            dsym = fds[v].to_i32
          else
            @pos = pos
            @bits = bits
            @cnt = cnt
            dsym = slow_decode(dist)
            pos = @pos
            bits = @bits
            cnt = @cnt
          end

          raise DecodeError.new("inflate: bad distance symbol") if dsym > 29
          len_dist = dist_base[dsym]
          extra = dist_extra[dsym]
          if extra > 0
            mask = (1_u32 << extra) - 1
            len_dist &+= (bits & mask).to_i32
            bits >>= extra
            cnt &-= extra
          end
          raise DecodeError.new("inflate: distance too far back") if len_dist > out_pos

          dst = out_ptr + out_pos
          src = dst - len_dist
          if len_dist >= 8
            # Copy in 8-byte chunks; the final chunk may write past
            # len (bounded by the +16 slack, invisible to the caller).
            rem = len
            while rem > 0
              dst.copy_from(src, 8)
              dst += 8
              src += 8
              rem &-= 8
            end
            out_pos &+= len
          elsif len_dist == 1
            # Replicate one byte, 8 at a time via a broadcast u64.
            u = src[0].to_u64 * 0x0101010101010101_u64
            rem = len
            while rem > 0
              dst.copy_from(pointerof(u).unsafe_as(Pointer(UInt8)), 8)
              dst += 8
              rem &-= 8
            end
            out_pos &+= len
          else
            # Short distances: byte-wise (overlapping window).
            rem = len
            while rem > 0
              dst[0] = src[0]
              dst += 1
              src += 1
              rem &-= 1
            end
            out_pos &+= len
          end
        end

        @bits = bits
        @cnt = cnt
        @pos = pos
        @out_pos = out_pos
      end
    end
  end
end
