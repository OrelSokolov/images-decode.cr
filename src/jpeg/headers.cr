# Marker/segment parsing — port of zune-jpeg headers.rs.

module Images
  module JPEG
    module Headers
      extend self

      # B.2.4.2 Huffman table-specification syntax.
      def parse_huffman(decoder : JpegDecoder) : Nil
        length = decoder.stream.get_u16_be_err
        raise DecodeError.new("Invalid Huffman length in image") if length < 2
        dht_length = (length - 2).to_i32

        while dht_length > 16
          ht_info = decoder.stream.get_u8_err
          # Third bit indicates DC or AC type.
          dc_or_ac = (ht_info >> 4) & 0xF
          # Position of this table; must be < 4.
          index = (ht_info & 0xF)

          if index >= MAX_COMPONENTS
            raise DecodeError.new("Invalid DHT index #{index}, expected between 0 and 3")
          end
          if dc_or_ac > 1
            raise DecodeError.new("Invalid DHT position #{dc_or_ac}, should be 0 or 1")
          end

          num_symbols = Bytes.new(17, 0)
          decoder.stream.read_bytes(16).copy_to(num_symbols.to_slice[1, 16])
          dht_length -= 1 + 16

          symbols_sum = num_symbols.sum { |b| b.to_i32 }
          if symbols_sum > 256
            raise DecodeError.new("Encountered Huffman table with excessive length in DHT")
          end
          if symbols_sum > dht_length
            raise DecodeError.new("Excessive Huffman table of length #{symbols_sum} found when header length is #{dht_length}")
          end
          dht_length -= symbols_sum

          symbols = Array(UInt8).new(256, 0)
          decoder.stream.read_bytes(symbols_sum).each_with_index do |b, i|
            symbols[i] = b
          end

          if dc_or_ac == 0
            decoder.dc_huffman_tables[index] = HuffmanTable.new(num_symbols, symbols, true)
          else
            decoder.ac_huffman_tables[index] = HuffmanTable.new(num_symbols, symbols, false)
          end
        end

        if dht_length > 0
          raise DecodeError.new("Bogus Huffman table definition")
        end
      end

      # B.2.4.1 Quantization table-specification syntax.
      def parse_dqt(decoder : JpegDecoder) : Nil
        length = decoder.stream.get_u16_be_err
        raise DecodeError.new("Invalid DQT length. Length should be greater than 2") if length < 2
        qt_length = (length - 2).to_i32

        # A single DQT header may carry multiple tables.
        while qt_length > 0
          qt_info = decoder.stream.get_u8_err
          # 0 = 8 bit otherwise 16 bit dqt.
          precision = (qt_info >> 4).to_i32
          table_position = (qt_info & 0x0f).to_i32
          precision_value = 64 * (precision + 1)

          if precision_value + 1 > qt_length
            raise DecodeError.new("Invalid QT table bytes left: #{qt_length}. Too small to construct a valid qt table which should be #{precision_value + 1} long")
          end

          dct_table = if precision == 0
            qt_values = decoder.stream.read_bytes(64)
            qt_length -= precision_value + 1
            JPEG.un_zig_zag(qt_values)
          elsif precision == 1
            qt_values = Slice(UInt16).new(64, 0)
            64.times { |i| qt_values[i] = decoder.stream.get_u16_be_err }
            qt_length -= precision_value + 1
            JPEG.un_zig_zag_u16(qt_values)
          else
            raise DecodeError.new("Expected QT precision value of either 0 or 1, found #{precision}")
          end

          if table_position >= MAX_COMPONENTS
            raise DecodeError.new("Too large table position for QT: #{table_position}, expected between 0 and 3")
          end

          decoder.qt_tables[table_position] = dct_table
        end
      end

      # B.2.2 Frame header syntax.
      def parse_start_of_frame(sof : SOFMarkers, decoder : JpegDecoder) : Nil
        if decoder.seen_sof
          raise DecodeError.new("Two Start of Frame Markers")
        end

        length = decoder.stream.get_u16_be_err
        # 8, 12 or 16 bits — only 8 supported.
        dt_precision = decoder.stream.get_u8_err
        if dt_precision != 8
          raise DecodeError.new("The library can only parse 8-bit images, the image has #{dt_precision} bits of precision")
        end

        img_height = decoder.stream.get_u16_be_err
        img_width = decoder.stream.get_u16_be_err
        decoder.info.height = img_height.to_i32
        decoder.info.width = img_width.to_i32

        if img_width == 0 || img_height == 0
          raise DecodeError.new("Image width or height is set to zero, cannot continue")
        end

        num_components = decoder.stream.get_u8_err
        if num_components == 0
          raise DecodeError.new("Number of components cannot be zero.")
        end

        expected = 8 + 3 * num_components.to_i32
        if length != expected
          raise DecodeError.new("Length of start of frame differs from expected #{expected}, value is #{length}")
        end

        if num_components == 1
          decoder.input_colorspace = ColorSpace::Luma
        end
        if num_components == 4 && decoder.input_colorspace == ColorSpace::YCbCr
          # https://entropymine.wordpress.com/2018/10/22/how-is-a-jpeg-images-color-type-determined/
          decoder.input_colorspace = ColorSpace::CMYK
        end

        decoder.info.num_components = num_components

        components = Array(Components).new(num_components)
        temp = Bytes.new(3)

        num_components.times do |pos|
          decoder.stream.read_bytes(3).copy_to(temp)
          components << Components.from(temp, pos.to_u8!)
        end

        decoder.seen_sof = true
        decoder.info.sof = sof
        decoder.components = components
      end

      # Start of scan.
      def parse_sos(decoder : JpegDecoder) : Nil
        ls = decoder.stream.get_u16_be_err
        ns = decoder.stream.get_u8_err

        seen = [-1] of Int32

        decoder.num_scans = ns

        if ls != 6 + 2 * ns
          raise DecodeError.new("Bad SOS length #{ls}, corrupt jpeg")
        end

        unless ns >= 1 && ns < 5
          raise DecodeError.new("Number of components in start of scan should be less than 4 but more than 0. Found #{ns}")
        end

        if decoder.info.num_components == 0
          raise DecodeError.new("Error decoding SOF Marker, Number of components cannot be zero.")
        end

        ns.times do |i|
          id = decoder.stream.get_u8_err
          if seen.includes?(id)
            raise DecodeError.new("Duplicate ID #{id} seen twice in the same component")
          end
          seen << id

          # Top 4 bits: dc huffman destination table; lower 4: ac.
          y = decoder.stream.get_u8_err

          j = 0
          while j < decoder.info.num_components
            break if decoder.components[j].id == id
            j += 1
          end

          if j == decoder.info.num_components
            raise DecodeError.new("Invalid component id #{id}, expected a value between 0 and #{decoder.components.size}")
          end

          decoder.components[j].dc_huff_table = ((y >> 4) & 0xF).to_i32
          decoder.components[j].ac_huff_table = (y & 0xF).to_i32
          decoder.z_order[i] = j
        end

        # Start of spectral / predictor selection (between 0 and 63).
        decoder.spec_start = decoder.stream.get_u8_err
        # End of spectral selection.
        decoder.spec_end = decoder.stream.get_u8_err

        bit_approx = decoder.stream.get_u8_err
        # successive approximation bit position high
        decoder.succ_high = bit_approx >> 4

        if decoder.spec_end > 63
          raise DecodeError.new("Invalid Se parameter #{decoder.spec_end}, range should be 0-63")
        end
        if decoder.spec_start > 63
          raise DecodeError.new("Invalid Ss parameter #{decoder.spec_start}, range should be 0-63")
        end
        if decoder.succ_high > 13
          raise DecodeError.new("Invalid Ah parameter #{decoder.succ_low}, range should be 0-13")
        end
        # successive approximation bit position low
        decoder.succ_low = bit_approx & 0xF
        if decoder.succ_low > 13
          raise DecodeError.new("Invalid Al parameter #{decoder.succ_low}, range should be 0-13")
        end
      end

      # Adobe APP14 segment: colorspace transform selector.
      def parse_app14(decoder : JpegDecoder) : Nil
        length = decoder.stream.get_u16_be_err.to_i32

        if length < 2 || !decoder.stream.has?(length - 2)
          raise DecodeError.new("Exhausted data")
        end
        if length < 14
          raise DecodeError.new("Too short of a length for App14 segment")
        end

        if decoder.stream.peek_str?(5, "Adobe")
          # adobe id (6) + version/flags0/flags1 (5)
          decoder.stream.skip(11)
          transform = decoder.stream.get_u8
          # https://exiftool.org/TagNames/JPEG.html#Adobe
          case transform
          when 0 then decoder.input_colorspace = ColorSpace::CMYK
          when 1 then decoder.input_colorspace = ColorSpace::YCbCr
          when 2 then decoder.input_colorspace = ColorSpace::YCCK
          else
            raise DecodeError.new("Unknown Adobe colorspace #{transform}")
          end
          length -= 14
        else
          length -= 2
        end
        decoder.stream.skip(length)
      end
    end
  end
end
