# Huffman bitstream decoder — port of zune-jpeg bitstream.rs.
#
# MSB-first bit reader with 64-bit lookahead buffer, marker detection
# inside the entropy stream (byte stuffing / RST), fast-AC decoding
# (stb_image-derived) and progressive DC/AC first/refine passes.

module Images
  module JPEG
    class BitStream
      property buffer : UInt64 = 0
        # Top-aligned MSB buffer (bit 63 = current bitstream bit).
        @aligned_buffer : UInt64 = 0
        getter bits_left : UInt8 = 0
        # Marker (RST/EOI) found during decoding, if any.
        property marker : Marker? = nil

        property successive_high : UInt8 = 0
        property successive_low : UInt8 = 0
        @spec_start : UInt8 = 0
        @spec_end : UInt8 = 0
        property eob_run : Int32 = 0
        property overread_by : Int32 = 0

        def initialize
        end

        def initialize(ah : UInt8, al : UInt8, spec_start : UInt8, spec_end : UInt8)
          @successive_high = ah
          @successive_low = al
          @spec_start = spec_start
          @spec_end = spec_end
        end

        def update_progressive_params(ah : UInt8, al : UInt8, spec_start : UInt8, spec_end : UInt8) : Nil
          @successive_high = ah
          @successive_low = al
          @spec_start = spec_start
          @spec_end = spec_end
        end

        # Restart markers: drop buffered bits, zero everything out.
        def reset : Nil
          @bits_left = 0
          @marker = nil
          @buffer = 0
          @aligned_buffer = 0
          @eob_run = 0
        end

        # --- Bit buffer primitives -------------------------------------

        @[AlwaysInline]
        private def peek_bits9 : Int32
          (@aligned_buffer >> 55).to_i32
        end

        @[AlwaysInline]
        private def peek_bits16 : Int32
          (@aligned_buffer >> 48).to_i32
        end

        @[AlwaysInline]
        private def drop_bits(n : Int) : Nil
          bl = @bits_left.to_i32 - n
          @bits_left = {bl, 0}.max.to_u8!
          @aligned_buffer = @aligned_buffer << n
        end

        @[AlwaysInline]
        private def get_bits(n : Int) : Int32
          return 0 if n == 0
          mask = (1_u64 << n) - 1
          bits = ((@aligned_buffer >> (64 - n)) & mask).to_i32
          @aligned_buffer = (@aligned_buffer << n) | (@aligned_buffer >> (64 - n))
          bl = @bits_left.to_i32 - n
          # The Rust original wraps; callers refill in time.
          @bits_left = bl < 0 ? (bl & 0xFF).to_u8! : bl.to_u8!
          bits
        end

        @[AlwaysInline]
        private def get_bit : UInt8
          k = (@aligned_buffer >> 63).to_u8
          drop_bits(1)
          k
        end

        # --- Refill ----------------------------------------------------

        private def has_zero(v : UInt32) : Bool
          # Stanford bithacks ZeroInWord: the Rust original is
          # `!X != 0` with `!` = bitwise NOT on u32, i.e. X misses a
          # high bit ⟺ some byte of v is exactly 0x00.
          ((((v & 0x7F7F7F7F) &+ 0x7F7F7F7F) | v) | 0x7F7F7F7F) != 0xFFFFFFFF
        end

        private def has_byte(b : UInt32, val : UInt8) : Bool
          has_zero(b ^ (0x01010101_u32 * val))
        end

        # Refill the bit buffer by up to 32 bits; false if a marker was hit.
        def refill(reader : Reader) : Bool
          if @bits_left < 32 && @marker.nil?
            if reader.has?(4)
              msb_buf = reader.get_u32_be
              unless has_byte(msb_buf, 255)
                @bits_left += 32
                @buffer = (@buffer << 32) | msb_buf
                @aligned_buffer = @buffer << (64 - @bits_left)
                return true
              end
              reader.rewind(4)
            end
            # Four single-byte refills: bytewise because the standard
            # allows markers mid-stream (RST) and byte stuffing.
            return false unless refill_byte(reader)
            return false unless refill_byte(reader)
            return false unless refill_byte(reader)
            return false unless refill_byte(reader)
            @aligned_buffer = @buffer << (64 - @bits_left)
          end
          true
        end

        private def refill_byte(reader : Reader) : Bool
          byte = reader.get_u8
          @overread_by += 1 if reader.eof?
          @buffer = (@buffer << 8) | byte
          @bits_left += 8
          if byte == 0xff
            next_byte = reader.get_u8
            if next_byte != 0
              while next_byte == 0xff
                next_byte = reader.get_u8
              end
              if next_byte != 0
                # Not byte stuffing — a marker: undo the byte append.
                @buffer >>= 8
                @bits_left -= 8
                if @bits_left != 0
                  @aligned_buffer = @buffer << (64 - @bits_left)
                end
                @marker = Marker.from_u8(next_byte) ||
                          raise(DecodeError.new("Unknown marker 0xFF#{next_byte.to_s(16)}"))
                return false
              end
            end
          end
          true
        end

        # --- Huffman decode --------------------------------------------

        # JPEG HUFF_EXTEND.
        @[AlwaysInline]
        private def huff_extend(x : Int32, s : Int32) : Int32
          x + (((x - (1 << (s - 1))) >> 31) & ((-1 << s) + 1))
        end

        # Resolve a symbol the fast lookup could not decode in
        # HUFF_LOOKAHEAD bits (16-bit slow path), then drop its bits.
        private def decode_huff(symbol : Int32, table : HuffmanTable) : Int32
          code_length = symbol >> HUFF_LOOKAHEAD
          symbol = symbol & ((1 << HUFF_LOOKAHEAD) - 1)
          if code_length > HUFF_LOOKAHEAD
            symbol = peek_bits16
            while code_length < 17
              break if symbol < table.maxcode.unsafe_fetch(code_length)
              code_length += 1
            end
            if code_length == 17
              raise DecodeError.new("Bad Huffman Code 0x#{symbol.to_s(16)}, corrupt JPEG")
            end
            symbol >>= (16 - code_length)
            symbol = table.values.unsafe_fetch((symbol + table.offset.unsafe_fetch(code_length)) & 0xFF).to_i32
          end
          drop_bits(code_length)
          symbol
        end

        # Decode the DC coefficient; updates the component's DC prediction.
        private def decode_dc(reader : Reader, dc_table : HuffmanTable, component : Components) : Nil
          refill(reader) if @bits_left < 32
          symbol = peek_bits9
          symbol = dc_table.lookup.unsafe_fetch(symbol)
          symbol = decode_huff(symbol, dc_table)
          if symbol != 0
            r = get_bits(symbol)
            symbol = huff_extend(r, symbol)
          end
          component.dc_pred = component.dc_pred &+ symbol
        end

        # Decode one 8x8 block (baseline). `block` must be zeroed by caller.
        # Returns true if any AC coefficient was written (the dequantized
        # value may still be zero — conservative is fine for the IDCT
        # shortcut, which only needs "definitely no AC").
        def decode_mcu_block(reader : Reader, dc_table : HuffmanTable,
                              ac_table : HuffmanTable, qt_table : Slice(Int32),
                              block : Slice(Int32), component : Components) : Bool
          ac_lookup = ac_table.ac_lookup

          pos = 1
          has_ac = false

          decode_dc(reader, dc_table, component)
          block.unsafe_put(0, component.dc_pred &* qt_table.unsafe_fetch(0))

          while pos < 64
            refill(reader)
            symbol = peek_bits9
            fast_ac = ac_lookup.unsafe_fetch(symbol)
            symbol = ac_table.lookup.unsafe_fetch(symbol)

            if fast_ac != 0
              # FAST AC path.
              pos += ((fast_ac >> 4) & 15).to_i32 # run
              t_pos = UN_ZIGZAG.unsafe_fetch({pos, 63}.min) & 63

              block.unsafe_put(t_pos, (fast_ac >> 8).to_i32 &* qt_table.unsafe_fetch(t_pos)) # value
              drop_bits((fast_ac & 15).to_i32)
              pos += 1
              has_ac = true
            else
              symbol = decode_huff(symbol, ac_table)

              r = symbol >> 4
              symbol &= 15

              if symbol != 0
                pos += r
                r = get_bits(symbol)
                symbol = huff_extend(r, symbol)
                t_pos = UN_ZIGZAG.unsafe_fetch(pos & 63) & 63

                block.unsafe_put(t_pos, symbol &* qt_table.unsafe_fetch(t_pos))
                pos += 1
                has_ac = true
              elsif r != 15
                # EOB — end of block.
                return has_ac
              else
                # ZRL — skip 16 zero coefficients.
                pos += 16
              end
            end
          end
          has_ac
        end

        # --- Progressive passes ----------------------------------------

        def decode_prog_dc_first(reader : Reader, dc_table : HuffmanTable,
                                 block : Slice(Int16), component : Components) : Nil
          decode_dc(reader, dc_table, component)
          block[0] = (component.dc_pred.to_i16! &* (1_i16 << @successive_low))
        end

        def decode_prog_dc_refine(reader : Reader, block : Slice(Int16)) : Nil
          refill(reader) if @bits_left < 1
          if get_bit == 1
            block[0] = block[0] &+ (1_i16 << @successive_low)
          end
        end

        def decode_mcu_ac_first(reader : Reader, ac_table : HuffmanTable,
                                block : Slice(Int16)) : Nil
          shift = @successive_low
          fast_ac = ac_table.ac_lookup
          k = @spec_start.to_i32

          loop do
            refill(reader)

            symbol = peek_bits9
            fac = fast_ac.unsafe_fetch(symbol)
            symbol = ac_table.lookup.unsafe_fetch(symbol)

            if fac != 0
              # fast ac path
              k += ((fac >> 4) & 15).to_i32 # run
              block.unsafe_put(UN_ZIGZAG.unsafe_fetch({k, 63}.min) & 63, (fac >> 8) &* (1_i16 << shift))
              drop_bits((fac & 15).to_i32)
              k += 1
            else
              symbol = decode_huff(symbol, ac_table)

              r = symbol >> 4
              symbol &= 15

              if symbol != 0
                k += r
                r = get_bits(symbol)
                symbol = huff_extend(r, symbol)
                block.unsafe_put(UN_ZIGZAG.unsafe_fetch(k & 63) & 63, symbol.to_i16! &* (1_i16 << shift))
                k += 1
              else
                if r != 15
                  @eob_run = 1 << r
                  @eob_run += get_bits(r)
                  @eob_run -= 1
                  break
                end
                k += 16
              end
            end

            break if k > @spec_end
          end
        end

        def decode_mcu_ac_refine(reader : Reader, table : HuffmanTable,
                                 block : Slice(Int16)) : Nil
          bit = 1_i16 << @successive_low
          k = @spec_start.to_i32

          if @eob_run == 0
            loop do # 'no_eob
              refill(reader)

              symbol = peek_bits9
              symbol = table.lookup.unsafe_fetch(symbol)
              symbol = decode_huff(symbol, table)

              r = symbol >> 4
              symbol &= 15

              if symbol == 0
                if r != 15
                  # EOB run is 2^r + bits.
                  @eob_run = 1 << r
                  @eob_run += get_bits(r)
                  break # 'no_eob
                end
              else
                unless symbol == 1
                  raise DecodeError.new("Bad Huffman code, corrupt JPEG?")
                end
                # sign bit
                symbol = get_bit == 1 ? bit.to_i32 : -bit.to_i32
              end

              # Advance over already-nonzero coefficients, appending
              # correction bits to the non-zeroes.
              if k <= @spec_end
                loop do # 'advance_nonzero
                  pos = UN_ZIGZAG.unsafe_fetch(k & 63) & 63
                  coefficient = block.unsafe_fetch(pos)

                  if coefficient != 0
                    if get_bit == 1 && (coefficient & bit) == 0
                      if coefficient >= 0
                        block.unsafe_put(pos, coefficient &+ bit)
                      else
                        block.unsafe_put(pos, coefficient &- bit)
                      end
                    end
                    refill(reader) if @bits_left < 1
                  else
                    r -= 1
                    break if r < 0
                  end

                  break if k == @spec_end
                  k += 1
                end
              end

              if symbol != 0
                pos = UN_ZIGZAG.unsafe_fetch(k & 63)
                block.unsafe_put(pos & 63, symbol.to_i16!)
              end

              k += 1
              break if k > @spec_end
            end
          end

          if @eob_run > 0
            # Only if the block is not purely zeroes.
            if block[1, 63].any? { |v| v != 0 }
              refill(reader)

              while k <= @spec_end
                pos = UN_ZIGZAG.unsafe_fetch(k & 63) & 63
                coefficient = block.unsafe_fetch(pos)

                if coefficient != 0 && get_bit == 1
                  if (coefficient & bit) == 0
                    if coefficient >= 0
                      block.unsafe_put(pos, coefficient &+ bit)
                    else
                      block.unsafe_put(pos, coefficient &- bit)
                    end
                  end
                end
                refill(reader) if @bits_left < 1
                k += 1
              end
            end
            @eob_run -= 1
          end
        end
      end
    end
  end
