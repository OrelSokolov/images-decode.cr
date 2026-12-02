# Miscellaneous tables and helpers — port of zune-jpeg misc.rs.

module Images
  module JPEG
    MAX_COMPONENTS = 4

    # Undo run-length encoding of coefficients by placing them in natural order.
    UN_ZIGZAG = [
      0,  1,  8, 16,  9,  2,  3, 10,
      17, 24, 32, 25, 18, 11,  4,  5,
      12, 19, 26, 33, 40, 48, 41, 34,
      27, 20, 13,  6,  7, 14, 21, 28,
      35, 42, 49, 56, 57, 50, 43, 36,
      29, 22, 15, 23, 30, 37, 44, 51,
      58, 59, 52, 45, 38, 31, 39, 46,
      53, 60, 61, 54, 47, 55, 62, 63,
      # Prevent overflowing
      63, 63, 63, 63, 63, 63, 63, 63,
      63, 63, 63, 63, 63, 63, 63, 63,
    ] of Int32

    # SOF markers: the type of encoding, lossy/lossless, Huffman/arithmetic.
    enum SOFMarkers
      BaselineDct
      ExtendedSequentialHuffman
      ProgressiveDctHuffman
      LosslessHuffman
      ExtendedSequentialDctArithmetic
      ProgressiveDctArithmetic
      LosslessArithmetic

      def self.from_int(int : UInt16) : SOFMarkers?
        case int
        when 0xFFC0 then BaselineDct
        when 0xFFC2 then ProgressiveDctHuffman
        when 0xFFCA then ProgressiveDctArithmetic
        when 0xFFC3 then LosslessHuffman
        when 0xFFCB then LosslessArithmetic
        when 0xFFC1 then ExtendedSequentialHuffman
        when 0xFFC9 then ExtendedSequentialDctArithmetic
        else             nil
        end
      end

      def sequential_dct? : Bool
        self == BaselineDct || self == ExtendedSequentialHuffman ||
          self == ExtendedSequentialDctArithmetic
      end

      def progressive? : Bool
        self == ProgressiveDctHuffman || self == ProgressiveDctArithmetic
      end
    end

    # Un-zig-zag a quantization table read from a DQT segment.
    def self.un_zig_zag(a : Bytes) : Slice(Int32)
      output = Slice(Int32).new(64, 0)
      64.times do |i|
        output[UN_ZIGZAG[i]] = a[i].to_i32
      end
      output
    end

    def self.un_zig_zag_u16(a : Slice(UInt16)) : Slice(Int32)
      output = Slice(Int32).new(64, 0)
      64.times do |i|
        output[UN_ZIGZAG[i]] = a[i].to_i32
      end
      output
    end

    # Padded width: bytes added so width divides evenly into 8/16 depending
    # on the subsampling ratio.
    def self.calculate_padded_width(actual_width : Int32, sub_sample : SampleRatios) : Int32
      case sub_sample
      in SampleRatios::None, SampleRatios::V
        ((actual_width + 7) // 8) * 8
      in SampleRatios::H, SampleRatios::HV
        ((actual_width + 15) // 16) * 16
      end
    end

    # Set up component parameters from the SOF — mutates decoder fields
    # (h_max/v_max, MCU counts, component strides and quantization tables).
    def self.setup_component_params(img : JpegDecoder) : Nil
      img_width = img.width
      img_height = img.height

      # Adobe APP14 with transform 0 may mark 3-component images as CMYK;
      # defer that decision until the component count is known (see
      # https://docs.oracle.com/javase/6/docs/api/javax/imageio/metadata/doc-files/jpeg_metadata.html).
      if img.components.size == 3 && img.input_colorspace == ColorSpace::CMYK
        img.input_colorspace = ColorSpace::RGB
      end

      img.components.each do |component|
        img.h_max = {img.h_max, component.horizontal_sample}.max
        img.v_max = {img.v_max, component.vertical_sample}.max
        img.mcu_width = img.h_max * 8
        img.mcu_height = img.v_max * 8
        img.mcu_x = (img_width + img.mcu_width - 1) // img.mcu_width
        img.mcu_y = (img_height + img.mcu_height - 1) // img.mcu_height

        img.is_interleaved = true if img.h_max != 1 || img.v_max != 1

        qt_table = img.qt_tables[component.quantization_table_number] ||
                   raise(DecodeError.new("No quantization table for component #{component.component_id}"))

        x = (img_width * component.horizontal_sample + img.h_max - 1) // img.h_max
        y = (img_height * component.horizontal_sample + img.h_max - 1) // img.v_max
        component.x = x
        component.w2 = img.mcu_x * component.horizontal_sample * 8
        component.y = y
        component.blocks_per_row = img.mcu_x * component.horizontal_sample
        component.quantization_table.copy_from(qt_table)
        # Scaled decode: the IDCT emits 8//scale samples per block edge,
        # so width_stride lives in scaled sample space. A component
        # 2x2-subsampled against the max factors (4:2:0 chroma) gets its
        # reduced IDCT doubled (libjpeg jdmaster.c "scale up the chroma
        # components via IDCT scaling rather than upsampling"): the plane
        # then comes out at full scaled size and needs no upsampling.
        n = 8 // img.scale
        if img.scale > 1 &&
           img.h_max == component.horizontal_sample * 2 &&
           img.v_max == component.vertical_sample * 2
          n *= 2
        end
        component.idct_block_size = n
        # Initially width_stride holds its horizontal subsampling.
        component.width_stride *= img.mcu_x * n
      end

      # Misaligned sampling-factors workaround: images in the wild with
      # Y at (2,2)/(2,1) and chroma not (1,1) need double-width upsample
      # destinations, or upsample_dest ends up too short.
      handle_that_annoying_bug = false
      y_component = img.components.find { |c| c.component_id == ComponentID::Y }
      if y_component && (y_component.horizontal_sample == 2 || y_component.vertical_sample == 2)
        handle_that_annoying_bug = true
      end
      if handle_that_annoying_bug
        img.components.each do |comp|
          if comp.component_id != ComponentID::Y &&
             (comp.horizontal_sample != 1 || comp.vertical_sample != 1)
            comp.fix_an_annoying_bug = 2
          end
        end
      end

      if img.is_mjpeg
        fill_default_mjpeg_tables(img)
      end
    end

    # MJPEG frames omit their DHT segments; inject the standard tables
    # from ITU-T T.81 annex K where missing (OpenDML AVI MJPG).
    def self.fill_default_mjpeg_tables(img : JpegDecoder) : Nil
      # Table K.3 (luminance DC)
      if img.dc_huffman_tables[0].nil?
        img.dc_huffman_tables[0] = HuffmanTable.new_unfilled(
          Bytes[0x00, 0x00, 0x01, 0x05, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x00, 0x00,
                0x00, 0x00, 0x00, 0x00, 0x00],
          Bytes[0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B],
          true)
      end
      # Table K.4 (chrominance DC)
      if img.dc_huffman_tables[1].nil?
        img.dc_huffman_tables[1] = HuffmanTable.new_unfilled(
          Bytes[0x00, 0x00, 0x03, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
                0x00, 0x00, 0x00, 0x00, 0x00],
          Bytes[0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B],
          true)
      end
      # Table K.5 (luminance AC)
      if img.ac_huffman_tables[0].nil?
        img.ac_huffman_tables[0] = HuffmanTable.new_unfilled(
          Bytes[0x00, 0x00, 0x02, 0x01, 0x03, 0x03, 0x02, 0x04, 0x03, 0x05, 0x05, 0x04,
                0x04, 0x00, 0x00, 0x01, 0x7D],
          Bytes[
            0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13,
            0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42,
            0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0, 0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A,
            0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x34, 0x35,
            0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A,
            0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67,
            0x68, 0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x83, 0x84,
            0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98,
            0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xB2, 0xB3,
            0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC7,
            0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1,
            0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4,
            0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA
          ],
          false)
      end
      # Table K.6 (chrominance AC)
      if img.ac_huffman_tables[1].nil?
        img.ac_huffman_tables[1] = HuffmanTable.new_unfilled(
          Bytes[0x00, 0x00, 0x02, 0x01, 0x02, 0x04, 0x04, 0x03, 0x04, 0x07, 0x05, 0x04,
                0x04, 0x00, 0x01, 0x02, 0x77],
          Bytes[
            0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51,
            0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1,
            0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0, 0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24,
            0x34, 0xE1, 0x25, 0xF1, 0x17, 0x18, 0x19, 0x1A, 0x26, 0x27, 0x28, 0x29, 0x2A,
            0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
            0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66,
            0x67, 0x68, 0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x82,
            0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x92, 0x93, 0x94, 0x95, 0x96,
            0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA,
            0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5,
            0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9,
            0xDA, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF2, 0xF3, 0xF4,
            0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA
          ],
          false)
      end
    end
  end
end
