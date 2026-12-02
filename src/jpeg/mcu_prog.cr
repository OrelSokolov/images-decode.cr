# Progressive decoding — port of zune-jpeg mcu_prog.rs.

module Images
  module JPEG
    class JpegDecoder
      # Hoisted per-scan state for the interleaved progressive DC
      # loop: everything the per-block loop needs, read once per scan
      # instead of once per block.
      record DCScan, comp : Components, table : HuffmanTable,
                     blk : Slice(Int16), hs : Int32, vs : Int32, stride : Int32

      # Decode a progressive image; stops on hard errors, returns
      # best-effort output for truncated scans.
      def decode_mcu_ycbcr_progressive(pixels : Bytes) : Nil
        JPEG.setup_component_params(self)

        # Coefficient storage per component (whole image).
        block = Array(Slice(Int16)).new(MAX_COMPONENTS) { Slice(Int16).new(0) }

        seen_scans = 1

        if @input_colorspace == ColorSpace::Luma && @is_interleaved
          reset_params
        end

        set_upsampling if @is_interleaved

        if @is_interleaved
          mcu_width = @mcu_x
          mcu_height = @mcu_y
        else
          mcu_width = (width + 7) // 8
          mcu_height = (height + 7) // 8
        end

        mcu_width64 = mcu_width * 64

        if @input_colorspace.num_components > @components.size
          raise DecodeError.new("Expected #{@input_colorspace.num_components} number of components but found #{@components.size}")
        end

        # One zeroed allocation backs every component's coefficient
        # store (slices are views into it); pooled across decodes.
        lens = @components.first(@input_colorspace.num_components).map do |comp|
          mcu_width64 * comp.vertical_sample * comp.horizontal_sample * mcu_height
        end
        block_store = take_pooled_block_store(lens.sum)
        @block_store = block_store
        block_offset = 0
        lens.each_with_index do |len, i|
          block[i] = block_store[block_offset, len]
          block_offset += len
        end

        stream = BitStream.new(@succ_high, @succ_low, @spec_start, @spec_end)

        # Resolve the first scan.
        parse_entropy_coded_data(stream, block)

        marker = stream.marker || raise(DecodeError.new("Marker missing where expected"))
        stream.marker = nil

        # If the marker is EOI we are done, otherwise keep scanning.
        while marker != Marker::EOI
          if marker == Marker::DHT
            Headers.parse_huffman(self)
          elsif marker == Marker::SOS
            Headers.parse_sos(self)

            stream.update_progressive_params(@succ_high, @succ_low, @spec_start, @spec_end)

            parse_entropy_coded_data(stream, block)

            begin
              marker = get_marker(stream)
              seen_scans += 1
              if seen_scans > @max_scans
                raise DecodeError.new("Too many scans, exceeded limit of #{@max_scans}")
              end
              stream.reset
              next
            rescue e : DecodeError
              raise e if e.message.try(&.starts_with?("Too many scans"))
              break # corrupt/truncated stream — keep what we have
            end
          else
            break
          end

          begin
            marker = get_marker(stream)
          rescue e : DecodeError
            break
          end
        end

        finish_progressive_decoding(block, pixels)
        release_plane_arena
      end

      def parse_entropy_coded_data(stream : BitStream, block : Array(Slice(Int16))) : Nil
        stream.reset
        @components.each { |c| c.dc_pred = 0 }

        if @num_scans > @input_colorspace.num_components
          raise DecodeError.new("Number of scans #{@num_scans} cannot be greater than number of components, #{@input_colorspace.num_components}")
        end

        if @num_scans == 1
          if @spec_end != 0 && @spec_start == 0
            raise DecodeError.new("Can't merge DC and AC corrupt jpeg")
          end
          # Non-interleaved data: one block at a time in trivial
          # scanline order.
          k = @z_order[0]
          if k >= @components.size
            raise DecodeError.new("Cannot find component #{k}, corrupt image")
          end

          comp = @components[k]
          if (comp.component_id == ComponentID::Y &&
              (comp.vertical_sample != 1 || comp.horizontal_sample != 1)) ||
             !@is_interleaved
            mcu_width = (width + 7) // 8
            mcu_height = (height + 7) // 8
          else
            mcu_width = @mcu_x
            mcu_height = @mcu_y
          end

          # Non-interleaved loop kept in its original shape (per-block
          # table resolution, branches on the scan-type fields):
          # hoisting the table/stride locals across this loop costs
          # measurable register pressure against the inlined bitstream
          # code, unlike the interleaved DC loop below where hoisting
          # into records measured a clear win.
          mcu_height.times do |i|
            mcu_width.times do |j|
              if @spec_start != 0 && @succ_high == 0 && stream.eob_run > 0
                # Handle EOB runs.
                stream.eob_run -= 1
                next
              end
              start = 64 * (j + i * comp.blocks_per_row)
              data = block[k][start, 64]

              if @spec_start == 0
                pos = comp.dc_huff_table & (MAX_COMPONENTS - 1)
                dc_table = @dc_huffman_tables[pos] ||
                           raise(DecodeError.new("Huffman table at index #{pos} not initialized"))

                if @succ_high == 0
                  # First scan for this MCU.
                  stream.decode_prog_dc_first(@stream, dc_table, data, comp)
                else
                  # Refining scan for this MCU.
                  stream.decode_prog_dc_refine(@stream, data)
                end
              else
                pos = comp.ac_huff_table
                if pos >= MAX_COMPONENTS
                  raise DecodeError.new("No huffman table for component: #{pos}")
                end
                ac_table = @ac_huffman_tables[pos] ||
                           raise(DecodeError.new("Huffman table at index #{pos} not initialized"))

                if @succ_high == 0
                  stream.decode_mcu_ac_first(@stream, ac_table, data)
                else
                  stream.decode_mcu_ac_refine(@stream, ac_table, data)
                end
              end

              @todo -= 1
              handle_rst(stream) if @todo == 0
            end
          end
        else
          if @spec_end != 0
            raise DecodeError.new("Can't merge dc and AC corrupt jpeg")
          end

          # Pre-checks + per-scan invariants (component, table, store,
          # strides) hoisted into one record per scan so the block
          # loop reads only locals.
          num_scans = @num_scans
          scans = Array(DCScan).new(num_scans)
          num_scans.times do |k|
            n = @z_order[k]
            if n >= @components.size
              raise DecodeError.new("Cannot find component #{n}, corrupt image")
            end
            component = @components[n]
            if component.dc_huff_table >= MAX_COMPONENTS ||
               @dc_huffman_tables[component.dc_huff_table].nil?
              raise DecodeError.new("No huffman table for component:#{component.dc_huff_table}")
            end
            scans << DCScan.new(component,
              @dc_huffman_tables[component.dc_huff_table].not_nil!,
              block[n], component.horizontal_sample, component.vertical_sample,
              component.blocks_per_row)
          end

          # Interleaved scan. Components shall not be interleaved in
          # progressive mode except for the DC coefficients of the
          # first scan.
          mcu_x = @mcu_x
          mcu_y = @mcu_y

          if @succ_high == 0
            mcu_y.times do |i|
              mcu_x.times do |j|
                num_scans.times do |k|
                  scan = scans.unsafe_fetch(k)
                  scan.vs.times do |v_samp|
                    y2 = (i * scan.vs + v_samp) * scan.stride
                    scan.hs.times do |h_samp|
                      position = 64 * (j * scan.hs + h_samp + y2)
                      stream.decode_prog_dc_first(@stream, scan.table,
                        scan.blk[position, 1], scan.comp)
                    end
                  end
                end
                # Wrapping subtraction: underflow gives a huge number that
                # simply never matches the restart countdown.
                @todo = @todo &- 1
                handle_rst(stream) if @todo == 0
              end
            end
          else
            mcu_y.times do |i|
              mcu_x.times do |j|
                num_scans.times do |k|
                  scan = scans.unsafe_fetch(k)
                  scan.vs.times do |v_samp|
                    y2 = (i * scan.vs + v_samp) * scan.stride
                    scan.hs.times do |h_samp|
                      position = 64 * (j * scan.hs + h_samp + y2)
                      stream.decode_prog_dc_refine(@stream, scan.blk[position, 1])
                    end
                  end
                end
                @todo = @todo &- 1
                handle_rst(stream) if @todo == 0
              end
            end
          end
        end
      end

      # Dequantize + IDCT + color convert the accumulated coefficients.
      def finish_progressive_decoding(block : Array(Slice(Int16)), pixels : Bytes) : Nil
        mcu_height = @is_interleaved ? @mcu_y : (height + 7) // 8

        padded_width = JPEG.calculate_padded_width(width, @sub_sample_ratio)

        # One scratch arena backs every component plane for this decode.
        upsampler_scratch_space = allocate_component_planes
        tmp = Slice(Int32).new(64, 0)

        @pixels_written = 0
        setup_post_process_state

        mcu_height.times do |i|
          @components.each_with_index do |component, position|
            next unless component.needed

            qt_table = component.quantization_table
            # IDCT samples per block edge for this component (doubled
            # when its subsampling is compensated by IDCT scaling).
            n = component.idct_block_size

            # The component block holds the whole channel; split it
            # evenly per MCU row.
            step = block[position].size // mcu_height
            start = i * step

            slice = block[position][start, step]
            mcu_x_comp = component.blocks_per_row

            component.vertical_sample.times do |k|
              mcu_x_comp.times do |j|
                # Block (k, j): k block-rows down the coefficient store;
                # the pixel plane advances a full IDCT row per block row.
                blk_start = (k * component.blocks_per_row + j) * 64

                # Dequantize; track whether any AC survives (non-zero
                # after quantization) for the IDCT shortcut.
                src = slice.to_unsafe + blk_start
                qt = qt_table.to_unsafe
                dst = tmp.to_unsafe
                has_ac = false
                x = 1
                dst[0] = src[0] &* qt[0]
                while x < 64
                  v = src[x] &* qt[x]
                  dst[x] = v
                  has_ac = true if v != 0
                  x += 1
                end

                IDCT.idct_block(n, tmp, component.raw_coeff.to_unsafe + component.idct_pos,
                  component.width_stride, has_ac)
                component.idct_pos += n
              end
              # IDCT rows advance stride-wise; skip to the next block row.
              component.idct_pos += (n - 1) * component.width_stride
            end
            component.idct_pos = 0
          end

          post_process(pixels, i, mcu_height, width, padded_width, upsampler_scratch_space)
        end
      end

      # Read until a marker or EOF is encountered.
      private def get_marker(stream : BitStream) : Marker
        if marker = stream.marker
          stream.marker = nil
          return marker
        end

        until @stream.eof?
          marker = @stream.get_u8_err

          if marker == 255
            r = @stream.get_u8_err
            # 0xFF 0xFF (some images are like that).
            while r == 255
              r = @stream.get_u8_err
            end

            if r != 0
              return Marker.from_u8(r) ||
                     raise(DecodeError.new("Unknown marker 0xFF#{r.to_s(16)}"))
            end
          end
        end
        raise DecodeError.new("Exhausted data")
      end
    end
  end
end
