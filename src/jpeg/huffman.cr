# Huffman decoding tables — port of zune-jpeg huffman.rs.

module Images
  module JPEG
    # Bits of lookahead for the bitstream decoder.
    HUFF_LOOKAHEAD = 9

    class HuffmanTable
      # Largest code of length k (element 0 unused).
      getter maxcode : Array(Int32)
      # Offset for codes of length k (element 0 unused).
      getter offset : Array(Int32)
      # Fast lookup table: top bits above HUFF_LOOKAHEAD hold the code
      # length, lower bits the symbol.
      getter lookup : Array(Int32)
      # Combined magnitude+value decode for small AC coefficients
      # (nil for DC tables).
      getter ac_lookup : Array(Int16)?

      # Symbols in order of increasing code length (DHT payload).
    getter values : Array(UInt8)

    @ac_lookup : Array(Int16)? = nil

      def initialize(codes : Bytes, values : Array(UInt8), is_dc : Bool)
        too_long_code = (HUFF_LOOKAHEAD + 1) << HUFF_LOOKAHEAD
        @maxcode = Array(Int32).new(18, 0)
        @offset = Array(Int32).new(18, 0)
        @lookup = Array(Int32).new(1 << HUFF_LOOKAHEAD, too_long_code)
        @values = values
        

        make_derived_table(is_dc, codes)
      end

      def self.new_unfilled(codes : Bytes, values : Bytes, is_dc : Bool) : HuffmanTable
        buf = Array(UInt8).new(256, 0)
        values.each_with_index { |v, i| buf[i] = v }
        new(codes, buf, is_dc)
      end

      # Compute derived values for a Huffman table; validates the table.
      private def make_derived_table(is_dc : Bool, bits : Bytes) : Nil
        huff_size = Array(UInt8).new(257, 0)
        huff_code = Array(UInt32).new(257, 0)

        # Figure C.1: table of Huffman code lengths for each symbol.
        p = 0
        (1..16).each do |l|
          i = bits[l].to_i32
          while i != 0
            huff_size[p] = l.to_u8
            p += 1
            i -= 1
          end
        end
        huff_size[p] = 0
        num_symbols = p

        # Generate the codes themselves; validate that the counts
        # represent a legal Huffman code tree.
        code = 0
        si = huff_size[0].to_i32

        p = 0
        while huff_size[p] != 0
          while huff_size[p].to_i32 == si
            huff_code[p] = code.to_u32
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
            @offset[l] = p - huff_code[p].to_i32
            p += bits[l]
          end
        end

        @offset[17] = 0
        @maxcode[17] = 0x000F_FFFF

        # Lookahead tables to speed up decoding: entries that can be
        # resolved in the first HUFF_LOOKAHEAD bits.
        p = 0
        (1..HUFF_LOOKAHEAD).each do |l|
          bits[l].times do
            look_bits = (huff_code[p] << (HUFF_LOOKAHEAD - l)).to_i32
            (1 << (HUFF_LOOKAHEAD - l)).times do
              @lookup[look_bits] = (l << HUFF_LOOKAHEAD) | @values[p]
              look_bits += 1
            end
            p += 1
          end
        end

        # AC fast path: decode magnitude and value of small ACs in one go.
        unless is_dc
          fast = Array(Int16).new(1 << HUFF_LOOKAHEAD, 255)
          num_symbols.times do |i|
            s = huff_size[i]
            if s <= HUFF_LOOKAHEAD
              c = (huff_code[i] << (HUFF_LOOKAHEAD - s)).to_i32
              m = 1 << (HUFF_LOOKAHEAD - s)
              m.times do |j|
                fast[c + j] = i.to_i16
              end
            end
          end

          fast_ac = Array(Int16).new(1 << HUFF_LOOKAHEAD, 0)
          (1 << HUFF_LOOKAHEAD).times do |i|
            fast_v = fast[i]
            if fast_v < 255
              rs = @values[fast_v]
              run = ((rs >> 4) & 15).to_i32
              mag_bits = (rs & 15).to_i32
              len = huff_size[fast_v].to_i32

              if mag_bits != 0 && (len + mag_bits) <= HUFF_LOOKAHEAD
                # Magnitude code followed by receive_extend code.
                k = ((i.to_i32 << len) & ((1 << HUFF_LOOKAHEAD) - 1)) >> (HUFF_LOOKAHEAD - mag_bits)
                m = 1 << (mag_bits - 1)
                k += ((-1 << mag_bits) + 1) if k < m

                # Only if the result fits into the fast AC table.
                if k >= -128 && k <= 127
                  encoded = (k << 8) + (run << 4) + (len + mag_bits)
                  fast_ac[i] = encoded.to_i16!
                end
              end
            end
          end
          @ac_lookup = fast_ac
        end

        # Validate symbols: DC table symbols must be in 0..15.
        if is_dc
          num_symbols.times do |i|
            raise DecodeError.new("Bad Huffman Table") if @values[i] > 15
          end
        end
      end
    end
  end
end
