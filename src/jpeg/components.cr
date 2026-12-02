# Component metadata from SOF — port of zune-jpeg components.rs.

module Images
  module JPEG
    enum ComponentID
      Y
      Cb
      Cr
      Q
    end

    enum SampleRatios
      HV
      V
      H
      None

      def sample : Int32
        case self
        in HV          then 4
        in V, H        then 2
        in None        then 1
        end
      end
    end

    # Component data from the start of frame, mutated throughout decoding.
    class Components
      property component_id : ComponentID
      property vertical_sample : Int32
      property horizontal_sample : Int32
      property dc_huff_table : Int32 = 0
      property ac_huff_table : Int32 = 0
      property quantization_table_number : UInt8
      property quantization_table : Slice(Int32)
      property dc_pred : Int32 = 0
      property width_stride : Int32
      property id : UInt8
      property needed : Bool = true
      # A whole-MCU-width channel of IDCT output pixels (i16).
      property raw_coeff : Slice(Int16) = Slice(Int16).new(0)
      # Upsampled destination for a scanline worth of subsampled data.
      property upsample_dest : Slice(Int16) = Slice(Int16).new(0)
      # Previous/current row carried across MCU boundaries (vertical upsampling).
      property row_up : Slice(Int16) = Slice(Int16).new(0)
      property row : Slice(Int16) = Slice(Int16).new(0)
      property first_row_upsample_dest : Slice(Int16) = Slice(Int16).new(0)
      property idct_pos : Int32 = 0
      property x : Int32 = 0
      property w2 : Int32 = 0
      property y : Int32 = 0
      property sample_ratio : SampleRatios = SampleRatios::None
      # IDCT output edge length in samples for this component's blocks
      # (8 unscaled; 8//scale when scaled, doubled for components whose
      # subsampling is compensated by IDCT scaling — see
      # JPEG.setup_component_params). Sample-space geometry (width_stride,
      # plane heights) derives from it; block-space geometry does not.
      property idct_block_size : Int32 = 8
      # Blocks per plane row (coefficient-store stride in 8x8-block
      # units). Unlike width_stride this is block space and never
      # shrinks under scaled decoding.
      property blocks_per_row : Int32 = 0
      # Copes with images whose chroma sampling is misaligned relative to Y
      # (see the zune-jpeg comment about horizontal subsampling oddities).
      property fix_an_annoying_bug : Int32 = 1

      # Create a new instance from three bytes of the start of frame.
      def self.from(a : Bytes, pos : UInt8) : Components
        id = case pos
             when 0 then ComponentID::Y
             when 1 then ComponentID::Cb
             when 2 then ComponentID::Cr
             when 3 then ComponentID::Q
             else
               raise DecodeError.new("Unknown component id found #{pos}, expected value between 1 and 4")
             end

        horizontal_sample = (a[1] >> 4).to_i32
        vertical_sample = (a[1] & 0x0f).to_i32
        quantization_table_number = a[2]
        if quantization_table_number >= MAX_COMPONENTS
          raise DecodeError.new("Too large quantization number #{quantization_table_number}, expected value between 0 and 3")
        end
        # Powers-of-two check: non-power-of-two ratios mean corrupt data.
        if horizontal_sample.zero? || (horizontal_sample & (horizontal_sample - 1)) != 0
          raise DecodeError.new("Horizontal sample is not a power of two (#{horizontal_sample}) cannot decode")
        end
        if vertical_sample.zero? || (vertical_sample & (vertical_sample - 1)) != 0
          raise DecodeError.new("Vertical sub-sample is not power of two (#{vertical_sample}) cannot decode")
        end

        new(id, horizontal_sample, vertical_sample,
            quantization_table_number, horizontal_sample, a[0])
      end

      def initialize(@component_id : ComponentID, @horizontal_sample : Int32,
                     @vertical_sample : Int32, @quantization_table_number : UInt8,
                     @width_stride : Int32, id_byte : UInt8)
        @quantization_table = Slice(Int32).new(64, 0)
        @id = id_byte
      end

      # Carry-over / upsampling destination planes are assigned by the
      # decoder from its shared scratch arena (see
      # JpegDecoder#allocate_component_planes); sizes and initialization
      # match the per-slice allocation this replaces.
    end
  end
end
