# Baseline (sequential) MCU decoding — port of zune-jpeg mcu.rs.

module Images
  module JPEG
    class JpegDecoder
      # Check for existence of DC and AC Huffman tables (outside hot path).
      def check_tables : Nil
        @components.each do |component|
          if component.dc_huff_table >= MAX_COMPONENTS ||
             @dc_huffman_tables[component.dc_huff_table].nil?
            raise DecodeError.new("No DC table for component #{component.component_id}")
          end
          if component.ac_huff_table >= MAX_COMPONENTS ||
             @ac_huffman_tables[component.ac_huff_table].nil?
            raise DecodeError.new("No AC table for component #{component.component_id}")
          end
        end
      end

      # Per-scan component state for the baseline MCU loop: everything
      # the per-block loop needs, resolved once per decode instead of
      # once per MCU.
      record BLComp, comp : Components, dc_table : HuffmanTable,
                      ac_table : HuffmanTable, qt_table : Slice(Int32),
                      raw : Pointer(Int16), stride : Int32,
                      hs : Int32, vs : Int32, needed : Bool

      # Decode MCUs and carry out post processing — the main hot path.
      def decode_mcu_ycbcr_baseline(pixels : Bytes) : Nil
        JPEG.setup_component_params(self)
        check_tables

        if @is_interleaved
          set_upsampling
          mcu_width = @mcu_x
          mcu_height = @mcu_y
        else
          # Non-interleaved ((1,1) subsampling): MCU counts are the
          # dimensions (+7 for padding) divided by 8.
          mcu_width = (width + 7) // 8
          mcu_height = (height + 7) // 8
        end

        if @input_colorspace.num_components > @components.size
          raise DecodeError.new("Expected #{@input_colorspace.num_components} number of components but found #{@components.size}")
        end

        if @input_colorspace == ColorSpace::Luma && @is_interleaved
          # Grayscale image with a down-sampled component: reset.
          reset_params
          mcu_width = (width + 7) // 8
          mcu_height = (height + 7) // 8
        end

        padded_width = JPEG.calculate_padded_width(width, @sub_sample_ratio)

        stream = BitStream.new
        tmp = Slice(Int32).new(64, 0)

        # One scratch arena backs every component plane for this decode
        # (raw_coeff holds one MCU row of IDCT output pixels per
        # component, plus the upsampling/carry-over planes).
        upsampler_scratch_space = allocate_component_planes

        @pixels_written = 0
        setup_post_process_state

        # Resolve per-component invariants (Huffman tables, planes,
        # strides) once: they do not change for the whole scan.
        blcomps = @components.map do |comp|
          BLComp.new(comp,
            @dc_huffman_tables[comp.dc_huff_table % MAX_COMPONENTS].not_nil!,
            @ac_huffman_tables[comp.ac_huff_table % MAX_COMPONENTS].not_nil!,
            comp.quantization_table, comp.raw_coeff.to_unsafe,
            comp.width_stride, comp.horizontal_sample, comp.vertical_sample,
            comp.needed)
        end

        mcu_height.times do |i|
          # Overreads beyond a threshold mean a truncated image;
          # best-effort returns what was decoded.
          break if stream.overread_by > 37

          decode_mcu_width(mcu_width, blcomps, tmp, stream)
          post_process(pixels, i, mcu_height, width, padded_width, upsampler_scratch_space)
        end

        release_plane_arena
      end

      def decode_mcu_width(mcu_width : Int32, blcomps : Array(BLComp),
                            tmp : Slice(Int32), stream : BitStream) : Nil
        mcu_width.times do |j|
          blcomps.each do |bl|
            dc_table = bl.dc_table
            ac_table = bl.ac_table
            qt_table = bl.qt_table

            bl.vs.times do |v_samp|
              bl.hs.times do |h_samp|
                # decode_mcu_block expects a zeroed block.
                tmp.fill(0)

                has_ac = stream.decode_mcu_block(@stream, dc_table, ac_table,
                  qt_table, tmp, bl.comp)

                if bl.needed
                  c2 = v_samp * 8
                  c3 = ((j * bl.hs) + h_samp) * 8
                  idct_position = bl.stride * c2 + c3

                  IDCT.idct_int(tmp, bl.raw + idct_position,
                    bl.stride, has_ac)
                end
              end
            end
          end
          @todo = {@todo - 1, 0}.max
          # Handle stream markers. The spec forbids markers inside
          # entropy-coded data except RST, but libjpeg-turbo tolerates
          # them — so do we (best effort).
          if marker = stream.marker
            if marker == Marker::EOI
              # Acknowledge and ignore EOI.
              stream.marker = nil
            elsif marker.rst?
              handle_rst(stream) if @todo == 0
            else
              parse_marker_inner(marker)
            end
          end
        end
      end

      # Handle RST markers; no-op if not using restarts.
      def handle_rst(stream : BitStream) : Nil
        @todo = @restart_interval

        if marker = stream.marker
          if marker.rst?
            # Reset stream and DC predictions for all components.
            stream.reset
            @components.each { |c| c.dc_pred = 0 }
          elsif marker == Marker::EOI
            # silent pass
          else
            raise DecodeError.new("Marker 0xFF#{marker.value.to_s(16)} found in bitstream, possibly corrupt jpeg")
          end
        end
      end

      # Row caches for post_process: the per-component sample planes are
      # allocated once per decode, so the arrays referencing them are too.
      @conv_samples : Array(Slice(Int16)) = Array(Slice(Int16)).new(0)
      @conv_first_samples : Array(Slice(Int16)) = Array(Slice(Int16)).new(0)
      @any_vertical_sample : Bool = false

      # Build the per-decode sample-plane arrays and the vertical-
      # sampling flag used by post_process (avoids per-MCU-row
      # allocations of Array#map).
      def setup_post_process_state : Nil
        @any_vertical_sample = @components.any? { |c|
          c.sample_ratio == SampleRatios::HV || c.sample_ratio == SampleRatios::V
        }
        @conv_samples = @components.map { |c|
          c.sample_ratio == SampleRatios::None ? c.raw_coeff : c.upsample_dest
        }
        @conv_first_samples = @components.map(&.first_row_upsample_dest)
      end

      # Upsample the just-decoded MCU row and color-convert rows into
      # the output buffer.
      def post_process(pixels : Bytes, i : Int32, mcu_height : Int32, width : Int32,
                       padded_width : Int32, upsampler_scratch_space : Slice(Int16)) : Nil
        px = @pixels_written

        is_vertically_sampled = @any_vertical_sample

        comp_len = @components.size

        if @is_interleaved
          @components.each do |comp|
            Upsampler.upsample(comp, mcu_height, i, upsampler_scratch_space, is_vertically_sampled)
          end

          if is_vertically_sampled
            if i > 0
              # Write the carried-over last row of the previous MCU.
              px = run_color_conv(px, pixels, @coeff * @v_max, @conv_first_samples,
                comp_len, width, padded_width)
            end

            # Save the last row for the next upsampling round.
            @components.each do |component|
              if component.sample_ratio != SampleRatios::H
                size = component.vertical_sample * component.width_stride * component.sample_ratio.sample
                last_bytes = component.raw_coeff[component.raw_coeff.size - size, size]
                component.first_row_upsample_dest.copy_from(last_bytes)
              end
            end
          end

          # Until the last MCU, the final stride is not upsampled yet
          # (no row below), so it is processed one iteration later.
          is_last_considered = is_vertically_sampled && (i != mcu_height - 1)
          num_iters = (8 - (is_last_considered ? 1 : 0)) * @coeff * @v_max

          px = run_color_conv(px, pixels, num_iters, @conv_samples,
            comp_len, width, padded_width)
        else
          px = run_color_conv(px, pixels, 8 * @coeff, @conv_samples,
            comp_len, width, padded_width)
        end

        @pixels_written = px
      end

      # Convert `num_iters` rows of sample planes into RGBA output rows
      # starting at byte offset `px`; returns the new offset.
      private def run_color_conv(px : Int32, pixels : Bytes, num_iters : Int32,
                                 samples : Array(Slice(Int16)), comp_len : Int32,
                                 width : Int32, padded_width : Int32) : Int32
        return scaled_color_conv(px, pixels, num_iters, samples, comp_len,
          width, padded_width) if @scale > 1

        out_comp = 4
        avail = (pixels.size - px) // (width * out_comp)
        avail = 0 if avail < 0
        sample_rows = samples[0].size // padded_width
        iters = {num_iters, avail, sample_rows}.min
        iters = 0 if iters < 0

        ColorConvert.color_convert_rows(samples, @input_colorspace, pixels,
          px, iters, width, padded_width)
        px + iters * width * out_comp
      end

      # Scaled decode: box-average s×s sample groups in component space
      # (before color conversion), emitting one output row per s input
      # rows. Rows arrive in order across calls, so accumulation state
      # lives on the decoder.
      @scale_sum : Array(Slice(Int32)) = Array(Slice(Int32)).new(0)
      @scale_avg : Array(Slice(Int16)) = Array(Slice(Int16)).new(0)
      @scale_count : Int32 = 0

      private def scaled_color_conv(px : Int32, pixels : Bytes, num_iters : Int32,
                                    samples : Array(Slice(Int16)), comp_len : Int32,
                                    width : Int32, padded_width : Int32) : Int32
        s = @scale
        width_out = (width + s - 1) // s
        # padded_width is a multiple of 8 (or 16), hence divisible by s.
        padded_out = padded_width // s
        out_comp = 4

        # (Re)size accumulation state if this is the first call.
        if @scale_sum.size != comp_len || @scale_sum[0].size != padded_width
          @scale_sum = Array.new(comp_len) { Slice(Int32).new(padded_width, 0) }
          @scale_avg = Array.new(comp_len) { Slice(Int16).new(padded_out, 0) }
          @scale_count = 0
        end

        div = s * s

        pos = 0
        while pos < num_iters
          # Stop when the output buffer is full.
          break if px + width_out * out_comp > pixels.size

          # Accumulate one input row.
          comp_len.times do |j|
            row = samples[j].to_unsafe + pos * padded_width
            sum_row = @scale_sum[j]
            k = 0
            while k < padded_width
              sum_row[k] = sum_row.unsafe_fetch(k) + row[k]
              k += 1
            end
          end
          @scale_count += 1
          pos += 1

          next unless @scale_count == s

          # Emit one averaged output row.
          comp_len.times do |j|
            sum_row = @scale_sum[j].to_unsafe
            out_row = @scale_avg[j].to_unsafe
            i = 0
            while i < padded_out
              acc = 0
              base = i * s
              c = 0
              while c < s
                acc += sum_row[base + c]
                c += 1
              end
              out_row[i] = ((acc + div // 2) // div).to_i16!
              i += 1
            end
          end
          comp_len.times { |j| @scale_sum[j].fill(0) }
          @scale_count = 0

          ColorConvert.color_convert_rows(@scale_avg, @input_colorspace, pixels,
            px, 1, width_out, padded_out)
          px += width_out * out_comp
        end
        px
      end
    end
  end
end
