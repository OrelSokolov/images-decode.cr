# JpegDecoder — main state machine, port of zune-jpeg decoder.rs.

module Images
  module JPEG
    # Image information extracted from the SOI/SOF markers.
    class ImageInfo
      property width : Int32 = 0
      property height : Int32 = 0
      property sof : SOFMarkers = SOFMarkers::BaselineDct
      property num_components : UInt8 = 0
    end

    class JpegDecoder
      property info : ImageInfo = ImageInfo.new
      property qt_tables : Array(Slice(Int32)?) = Array(Slice(Int32)?).new(MAX_COMPONENTS, nil)
      property dc_huffman_tables : Array(HuffmanTable?) = Array(HuffmanTable?).new(MAX_COMPONENTS, nil)
      property ac_huffman_tables : Array(HuffmanTable?) = Array(HuffmanTable?).new(MAX_COMPONENTS, nil)
      property components : Array(Components) = [] of Components

      property h_max : Int32 = 1
      property v_max : Int32 = 1
      property mcu_width : Int32 = 0
      property mcu_height : Int32 = 0
      property mcu_x : Int32 = 0
      property mcu_y : Int32 = 0
      property is_interleaved : Bool = false
      property sub_sample_ratio : SampleRatios = SampleRatios::None
      property input_colorspace : ColorSpace = ColorSpace::YCbCr
      property is_progressive : Bool = false

      property spec_start : UInt8 = 0
      property spec_end : UInt8 = 0
      property succ_high : UInt8 = 0
      property succ_low : UInt8 = 0
      property num_scans : UInt8 = 0
      property z_order : Array(Int32) = Array(Int32).new(MAX_COMPONENTS, 0)

      property restart_interval : Int32 = 0
      property todo : Int32 = 0x7FFF_FFFF

      property stream : Reader
      property headers_decoded : Bool = false
      property seen_sof : Bool = false
      property is_mjpeg : Bool = false
      # Rows emitted per MCU for post-processing (2 for the luma-out_buf case).
      property coeff : Int32 = 1
      # Output bytes written so far by post_process.
      property pixels_written : Int32 = 0

      # Scaled-decode factor (1, 2, 4 or 8; power of two): the output is
      # 1/s of the input dimensions, decoded in the DCT domain
      # libjpeg-style — each block's IDCT emits (8/s)×(8/s) samples
      # directly, and upsampling/color conversion run at the reduced
      # resolution. Sample-space geometry (strides, plane heights)
      # shrinks accordingly; block-space geometry does not.
      property scale : Int32 = 1

      # Maximum progressive scans accepted (DoS guard, as in zune-jpeg).
      getter max_scans : Int32 = 500

      def initialize(data : Bytes, @scale : Int32 = 1)
        @stream = Reader.new(data)
      end

      def width : Int32
        @info.width
      end

      def height : Int32
        @info.height
      end

      def width_out : Int32
        (width + @scale - 1) // @scale
      end

      def height_out : Int32
        (height + @scale - 1) // @scale
      end

      def dimensions : {Int32, Int32}?
        return nil unless @headers_decoded
        {@info.width, @info.height}
      end

      # Output is always RGBA8.
      def output_buffer_size : Int32
        width_out * height_out * 4
      end

      def decode : Bytes
        decode_headers
        out_buf = Bytes.new(output_buffer_size)
        decode_into(out_buf)
        out_buf
      end

      def decode_into(out_buf : Bytes) : Nil
        decode_headers

        expected_size = output_buffer_size
        if out_buf.size < expected_size
          raise DecodeError.new("Too small output, expected buffer with at least #{expected_size} bytes but got one with #{out_buf.size} bytes")
        end

        if @is_progressive
          decode_mcu_ycbcr_progressive(out_buf)
        else
          decode_mcu_ycbcr_baseline(out_buf)
        end
      end

      def decode_headers : Nil
        return if @headers_decoded

        # First two bytes should be the SOI marker.
        magic_bytes = @stream.get_u16_be_err
        if magic_bytes != 0xFFD8
          raise DecodeError.new("Illegal start bytes 0x#{magic_bytes.to_s(16)}")
        end

        last_byte = 0_u8
        bytes_before_marker = 0

        loop do
          m = @stream.get_u8_err

          # Some images have fill bytes (0xFF) or stuffing (0x00) inside
          # marker sequences: 0xFF 0xFF 0xDA, 0xFF 0x00 0xDA — skip them.
          if (m == 0xFF || m == 0) && last_byte == 0xFF
            while m == 0xFF || m == 0
              last_byte = m
              m = @stream.get_u8_err
            end
          end

          if last_byte == 0xFF
            marker = Marker.from_u8(m)
            if marker
              # More than 3 stray bytes before a marker: corrupt image,
              # best-effort continues (zune-jpeg non-strict behavior).
              bytes_before_marker = 0

              parse_marker_inner(marker)

              if marker == Marker::SOS
                @headers_decoded = true
                return
              end
            else
              bytes_before_marker = 0

              # Unknown marker: skip its segment by declared length.
              length = @stream.get_u16_be_err
              if length < 2
                raise DecodeError.new("Found a marker with invalid length: #{length}")
              end
              @stream.skip(length - 2)
            end
          end
          last_byte = m
          bytes_before_marker += 1
        end
      end

      def parse_marker_inner(m : Marker) : Nil
        case m
        when Marker::SOF0, Marker::SOF1
          Headers.parse_start_of_frame(SOFMarkers::BaselineDct, self)
        when Marker::SOF2
          @is_progressive = true
          Headers.parse_start_of_frame(SOFMarkers::ProgressiveDctHuffman, self)
        when .sof?
          # SOF3..SOF15 — lossless/arithmetic/unsupported schemes.
          raise DecodeError.new("Unsupported SOF marker 0xFF#{m.value.to_s(16)}")
        when Marker::APP0
          length = @stream.get_u16_be_err
          if length < 2
            raise DecodeError.new("Found a marker with invalid length: #{length}")
          end
          # MJPEG (AVI1 fourcc) detection.
          if length > 5 && @stream.has?(5)
            if @stream.peek_str?(5, "AVI1\0")
              @is_mjpeg = true
            end
            @stream.skip(5)
            length -= 5
          end
          @stream.skip({length - 2, 0}.max)
        when Marker::APP14
          Headers.parse_app14(self)
        when Marker::DQT
          Headers.parse_dqt(self)
        when Marker::DHT
          Headers.parse_huffman(self)
        when Marker::SOS
          Headers.parse_sos(self)
          # What follows is entropy-coded image data.
          return
        when Marker::EOI
          raise DecodeError.new("Premature End of image")
        when Marker::DAC, Marker::DNL
          raise DecodeError.new("Parsing of the header 0xFF#{m.value.to_s(16)} is not supported, cannot continue")
        when Marker::DRI
          if @stream.get_u16_be_err != 4
            raise DecodeError.new("Bad DRI length, Corrupt JPEG")
          end
          @restart_interval = @stream.get_u16_be_err.to_i32
          @todo = @restart_interval
        else
          # APP1/APP2/COM and the rest: skip by declared length.
          length = @stream.get_u16_be_err
          if length < 2
            raise DecodeError.new("Found a marker with invalid length: #{length}")
          end
          @stream.skip(length - 2)
        end
      end

      # Set up per-component upsampling ratios for down-sampled images.
      def set_upsampling : Nil
        # No sampling — return early.
        return if @h_max == @v_max && @h_max == 1

        case {@h_max, @v_max}
        when {1, 1} then @sub_sample_ratio = SampleRatios::None
        when {1, 2} then @sub_sample_ratio = SampleRatios::V
        when {2, 1} then @sub_sample_ratio = SampleRatios::H
        when {2, 2} then @sub_sample_ratio = SampleRatios::HV
        else
          raise DecodeError.new("Unknown down-sampling method (#{@h_max},#{@v_max}), cannot continue")
        end

        @components.each do |comp|
          hs = @h_max // comp.horizontal_sample
          vs = @v_max // comp.vertical_sample

          case {hs, vs}
          when {1, 1} then comp.sample_ratio = SampleRatios::None
          when {2, 1} then comp.sample_ratio = SampleRatios::H
          when {1, 2} then comp.sample_ratio = SampleRatios::V
          when {2, 2} then comp.sample_ratio = SampleRatios::HV
          else
            raise DecodeError.new("Unknown down-sampling method (#{hs},#{vs}), cannot continue")
          end
        end

        # Scaled decode: a component whose subsampling was compensated by
        # doubling its reduced-IDCT size (see JPEG.setup_component_params)
        # comes out at full scaled size — mark it as not needing
        # upsampling, like libjpeg does.
        if @scale > 1
          min_n = 8 // @scale
          @components.each do |comp|
            if comp.idct_block_size > min_n
              comp.sample_ratio = SampleRatios::None
            end
          end
        end
      end

      # Shared scratch arena: one GC allocation backing every per-component
      # plane of a decode — raw_coeff, upsample destinations, carry-over
      # rows and the upsampler scratch. Slices are views into the arena;
      # the zero-initialization matches the per-slice `Slice.new(n, 0)`
      # this replaces, and the first-row carry regions are re-filled
      # with 128 (their old per-slice initializer).
      @scratch_arena : Slice(Int16) = Slice(Int16).new(0)
      @scratch_used : Int32 = 0

      # Process-wide pool of the last-used plane arena: decoding many
      # images in sequence reuses one allocation instead of feeding
      # garbage to the GC on every decode. The arena is zeroed on
      # take-out, matching the fresh-allocation semantics exactly.
      @@plane_pool_lock = Mutex.new
      @@plane_pool : Slice(Int16) = Slice(Int16).new(0)

      private def take_pooled_plane_arena(total : Int32) : Slice(Int16)
        arena = @@plane_pool_lock.synchronize do
          taken = @@plane_pool
          @@plane_pool = Slice(Int16).new(0)
          taken
        end
        if arena.size >= total
          arena.fill(0)
          return arena
        end
        Slice(Int16).new(total, 0)
      end

      # Same pooling for the progressive whole-image coefficient store.
      @@block_pool : Slice(Int16) = Slice(Int16).new(0)
      @block_store : Slice(Int16) = Slice(Int16).new(0)

      def take_pooled_block_store(total : Int32) : Slice(Int16)
        store = @@plane_pool_lock.synchronize do
          taken = @@block_pool
          @@block_pool = Slice(Int16).new(0)
          taken
        end
        if store.size >= total
          store.fill(0)
          return store
        end
        Slice(Int16).new(total, 0)
      end

      private def release_plane_arena : Nil
        @@plane_pool_lock.synchronize do
          if @scratch_arena.size > @@plane_pool.size
            @@plane_pool = @scratch_arena
          end
          if @block_store.size > @@block_pool.size
            @@block_pool = @block_store
          end
        end
      end

      private def scratch_take(len : Int32) : Slice(Int16)
        view = Slice.new(@scratch_arena.to_unsafe + @scratch_used, len)
        @scratch_used += len
        view
      end

      # Allocate the arena and hand out the component planes. Must run
      # after all sampling parameters (ratios, strides) are final.
      # Returns the upsampler scratch slice.
      def allocate_component_planes : Slice(Int16)
        interleaved = @is_interleaved
        total = 0
        @components.each do |comp|
          total += comp.width_stride * comp.vertical_sample * comp.idct_block_size # raw_coeff
          if interleaved
            if comp.sample_ratio == SampleRatios::V || comp.sample_ratio == SampleRatios::HV
              total += comp.width_stride * comp.vertical_sample # row
              total += comp.width_stride * comp.vertical_sample # row_up
            end
            total += comp.vertical_sample * comp.width_stride * comp.sample_ratio.sample # first_row
            if comp.sample_ratio != SampleRatios::None
              total += comp.width_stride * comp.sample_ratio.sample * comp.fix_an_annoying_bug * comp.idct_block_size # upsample_dest
            end
          end
        end
        total += @components[0].width_stride if interleaved # upsampler scratch

        @scratch_arena = take_pooled_plane_arena(total)
        @scratch_used = 0

        @components.each do |comp|
          comp.needed = true
          comp.raw_coeff = scratch_take(comp.width_stride * comp.vertical_sample * comp.idct_block_size)
          if interleaved
            if comp.sample_ratio == SampleRatios::V || comp.sample_ratio == SampleRatios::HV
              comp.row = scratch_take(comp.width_stride * comp.vertical_sample)
              comp.row_up = scratch_take(comp.width_stride * comp.vertical_sample)
            end
            first = scratch_take(comp.vertical_sample * comp.width_stride * comp.sample_ratio.sample)
            first.fill(128)
            comp.first_row_upsample_dest = first
            if comp.sample_ratio != SampleRatios::None
              comp.upsample_dest =
                scratch_take(comp.width_stride * comp.sample_ratio.sample * comp.fix_an_annoying_bug * comp.idct_block_size)
            end
          end
        end

        return scratch_take(0) unless interleaved
        scratch_take(@components[0].width_stride)
      end

      # Grayscale images with down-sampled components: the subsampling
      # calculations are wrong for them, so reset to (1,1).
      def reset_params : Nil
        @h_max = 1
        @v_max = 1
        @sub_sample_ratio = SampleRatios::None
        @is_interleaved = false
        @components[0].vertical_sample = 1
        @components[0].width_stride = ((width + 7) // 8) * (8 // @scale)
        @components[0].idct_block_size = 8 // @scale
        @components[0].blocks_per_row = (width + 7) // 8
        @components[0].horizontal_sample = 1
      end
    end
  end
end
