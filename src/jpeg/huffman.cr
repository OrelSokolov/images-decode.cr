# Huffman decoding tables — port of zune-jpeg huffman.rs.
#
# All derived state lives in two (DC) / three (AC) flat buffers carved
# into views once at construction, so a table costs 2-3 allocations
# total and the hot-path getters return precomputed Slice views.

module Images
  module JPEG
    # Bits of lookahead for the bitstream decoder.
    HUFF_LOOKAHEAD = 9

    # Process-wide cache of derived Huffman tables, keyed by the raw DHT
    # payload (codes + values + DC flag). Table derivation is pure and
    # tables are immutable after construction, so sharing is safe; the
    # standard Annex-K tables repeat across most images, so a decode
    # usually pays the build cost once per process.
    HUFF_CACHE_LIMIT = 32

    @@huff_cache_lock = Mutex.new
    @@huff_cache = Hash(UInt64, Tuple(Bytes, Bytes, Bool, HuffmanTable)).new

    def self.cached_huffman_table(codes : Bytes, values : Bytes, is_dc : Bool) : HuffmanTable
      key = huff_cache_key(codes, values, is_dc)
      @@huff_cache_lock.synchronize do
        if entry = @@huff_cache[key]?
          return entry[3] if entry[0] == codes && entry[1] == values && entry[2] == is_dc
        end
        table = HuffmanTable.new(codes, values, is_dc)
        @@huff_cache.clear if @@huff_cache.size >= HUFF_CACHE_LIMIT
        @@huff_cache[key] = {codes.dup, values.dup, is_dc, table}
        table
      end
    end

    private def self.huff_cache_key(codes : Bytes, values : Bytes, is_dc : Bool) : UInt64
      h = 0xcbf29ce484222325_u64
      cp = codes.to_unsafe
      i = 0
      while i < codes.size
        h = (h ^ cp[i].to_u64) &* 0x100000001b3
        i += 1
      end
      vp = values.to_unsafe
      i = 0
      while i < values.size
        h = (h ^ vp[i].to_u64) &* 0x100000001b3
        i += 1
      end
      (h ^ (is_dc ? 1_u64 : 0_u64)) &* 0x100000001b3
    end

    class HuffmanTable
      # Largest code of length k (element 0 unused).
      getter maxcode : Slice(Int32)
      # Offset for codes of length k (element 0 unused).
      getter offset : Slice(Int32)
      # Fast lookup table: top bits above HUFF_LOOKAHEAD hold the code
      # length, lower bits the symbol.
      getter lookup : Slice(Int32)
      # Combined magnitude+value decode for small AC coefficients
      # (empty slice for DC tables).
      getter ac_lookup : Slice(Int16)

      # Symbols in order of increasing code length (DHT payload),
      # zero-padded to 256.
      getter values : Slice(UInt8)

      def initialize(codes : Bytes, values : Bytes, is_dc : Bool)
        too_long_code = (HUFF_LOOKAHEAD + 1) << HUFF_LOOKAHEAD
        # [maxcode(18) | offset(18) | lookup(512) | huff_code temp(257)]
        i32_store = Slice(Int32).new(18 + 18 + (1 << HUFF_LOOKAHEAD) + 257, 0)
        @maxcode = i32_store[0, 18]
        @offset = i32_store[18, 18]
        @lookup = i32_store[36, 1 << HUFF_LOOKAHEAD]
        # Unresolved lookahead entries encode "length 10" (slow path).
        @lookup.fill(too_long_code)
        huff_code = i32_store[36 + (1 << HUFF_LOOKAHEAD), 257]

        # [values(256) | huff_size temp(257)]
        u8_store = Slice(UInt8).new(256 + 257, 0)
        @values = u8_store[0, 256]
        values.each_with_index { |v, i| @values[i] = v if i < 256 }
        huff_size = u8_store[256, 257]

        if is_dc
          @ac_lookup = Slice(Int16).new(0)
        else
          # [fast temp(512) | ac_lookup(512)]
          i16_store = Slice(Int16).new((1 << HUFF_LOOKAHEAD) + (1 << HUFF_LOOKAHEAD), 0)
          fast = i16_store[0, 1 << HUFF_LOOKAHEAD]
          # 255 marks "no symbol decodes in these bits" for AC tables.
          fast.fill(255)
          @ac_lookup = i16_store[1 << HUFF_LOOKAHEAD, 1 << HUFF_LOOKAHEAD]
          make_derived_table(is_dc, codes, huff_size, huff_code, fast)
          return
        end
        make_derived_table(is_dc, codes, huff_size, huff_code, Slice(Int16).new(0))
      end

      def self.new_unfilled(codes : Bytes, values : Bytes, is_dc : Bool) : HuffmanTable
        JPEG.cached_huffman_table(codes, values, is_dc)
      end

      # Compute derived values for a Huffman table; validates the table.
      private def make_derived_table(is_dc : Bool, bits : Bytes,
                                     huff_size : Slice(UInt8),
                                     huff_code : Slice(Int32),
                                     fast : Slice(Int16)) : Nil
        huff_size_p = huff_size.to_unsafe
        huff_code_p = huff_code.to_unsafe

        # Figure C.1: table of Huffman code lengths for each symbol.
        p = 0
        (1..16).each do |l|
          i = bits[l].to_i32
          while i != 0
            huff_size_p[p] = l.to_u8
            p += 1
            i -= 1
          end
        end
        huff_size_p[p] = 0
        num_symbols = p

        # Generate the codes themselves; validate that the counts
        # represent a legal Huffman code tree.
        code = 0
        si = huff_size_p[0].to_i32

        p = 0
        while huff_size_p[p] != 0
          while huff_size_p[p].to_i32 == si
            huff_code_p[p] = code
            code += 1
            p += 1
          end
          # Maximum code of length si, pre-shifted by 16-k bits.
          @maxcode[si] = code << (16 - si)
          if code >= (1 << si)
            raise DecodeError.new("Bad Huffman Table")
          end
          code <<= 1
          si += 1
        end

        # Figure F.15: decoding tables for bit-sequential decoding.
        p = 0
        (0..16).each do |l|
          if bits[l] == 0
            @maxcode[l] = -1
          else
            @offset[l] = p - huff_code_p[p]
            p += bits[l]
          end
        end

        @offset[17] = 0
        @maxcode[17] = 0x000F_FFFF

        # Lookahead tables to speed up decoding: entries that can be
        # resolved in the first HUFF_LOOKAHEAD bits.
        lookup_p = @lookup.to_unsafe
        values_p = @values.to_unsafe
        p = 0
        (1..HUFF_LOOKAHEAD).each do |l|
          bits[l].times do
            look_bits = huff_code_p[p] << (HUFF_LOOKAHEAD - l)
            val = (l << HUFF_LOOKAHEAD) | values_p[p]
            n = 1 << (HUFF_LOOKAHEAD - l)
            j = 0
            while j < n
              lookup_p[look_bits + j] = val
              j += 1
            end
            p += 1
          end
        end

        # AC fast path: decode magnitude and value of small ACs in one go.
        unless is_dc
          num_symbols.times do |i|
            s = huff_size_p[i]
            if s <= HUFF_LOOKAHEAD
              c = huff_code_p[i] << (HUFF_LOOKAHEAD - s)
              m = 1 << (HUFF_LOOKAHEAD - s)
              v = i.to_i16
              j = 0
              while j < m
                fast.to_unsafe[c + j] = v
                j += 1
              end
            end
          end

          fast_ac_p = @ac_lookup.to_unsafe
          values_p2 = @values.to_unsafe
          (1 << HUFF_LOOKAHEAD).times do |i|
            fast_v = fast.to_unsafe[i]
            if fast_v < 255
              rs = values_p2[fast_v]
              run = ((rs >> 4) & 15).to_i32
              mag_bits = (rs & 15).to_i32
              len = huff_size_p[fast_v].to_i32

              if mag_bits != 0 && (len + mag_bits) <= HUFF_LOOKAHEAD
                # Magnitude code followed by receive_extend code.
                k = ((i << len) & ((1 << HUFF_LOOKAHEAD) - 1)) >> (HUFF_LOOKAHEAD - mag_bits)
                m = 1 << (mag_bits - 1)
                k += ((-1 << mag_bits) + 1) if k < m

                # Only if the result fits into the fast AC table.
                if k >= -128 && k <= 127
                  encoded = (k << 8) + (run << 4) + (len + mag_bits)
                  fast_ac_p[i] = encoded.to_i16!
                end
              end
            end
          end
        end

        # Validate symbols: DC table symbols must be in 0..15.
        if is_dc
          num_symbols.times do |i|
            raise DecodeError.new("Bad Huffman Table") if values_p[i] > 15
          end
        end
      end
    end
  end
end
