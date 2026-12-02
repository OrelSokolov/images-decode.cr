# Bi-linear ("triangle filter") upsampling — port of zune-jpeg
# upsampler.rs + upsampler/scalar.rs + worker.upsample (libjpeg-turbo
# fancy upsampling): each output pixel is (3*A+B)/4.
#
# Hot kernels operate on raw pointers (no bounds checks, no
# intermediate Slice allocation).

module Images
  module JPEG
    module Upsampler
      extend self

      # Shared empty slice: passed where a kernel ignores the argument.
      private EMPTY = Slice(Int16).new(0)

      # Horizontal: output length is 2× input length.
      def upsample_horizontal(input : Slice(Int16), output : Slice(Int16)) : Nil
        inp = input.to_unsafe
        out = output.to_unsafe
        n = input.size

        out[0] = inp[0]
        out[1] = (inp[0] &* 3 &+ inp[1] &+ 2) >> 2

        i = 1
        out_i = 2
        while i < n - 1
          sample = inp[i] &* 3 &+ 2
          out[out_i] = (sample &+ inp[i - 1]) >> 2
          out[out_i + 1] = (sample &+ inp[i + 1]) >> 2
          i += 1
          out_i += 2
        end

        i_last = inp[n - 2]
        i_last1 = inp[n - 1]
        out[output.size - 2] = (i_last &* 3 &+ i_last1 &+ 2) >> 2
        out[output.size - 1] = i_last1
      end

      # Horizontal replication (libjpeg h2v1_upsample): each input
      # sample is emitted twice.
      private def upsample_horizontal_box(input : Slice(Int16),
                                          output : Slice(Int16)) : Nil
        inp = input.to_unsafe
        out = output.to_unsafe
        i = 0
        while i < input.size
          v = inp[i]
          out[i * 2] = v
          out[i * 2 + 1] = v
          i += 1
        end
      end

      # Vertical: for both output rows the input row carries weight 3;
      # the far neighbor (row above for the top row, row below for the
      # bottom one) carries weight 1.
      def upsample_vertical(input : Slice(Int16), in_near : Slice(Int16),
                             in_far : Slice(Int16), output : Slice(Int16)) : Nil
        inp = input.to_unsafe
        near = in_near.to_unsafe
        far = in_far.to_unsafe
        out = output.to_unsafe
        middle = output.size // 2

        i = 0
        while i < middle
          sample = (inp[i] &* 3 &+ 2)
          out[i] = (sample &+ near[i]) >> 2
          out[middle + i] = (sample &+ far[i]) >> 2
          i += 1
        end
      end

      # Horizontal+vertical: vertical pass into scratch, then two
      # horizontal passes (one per scanline to avoid edge bleed).
      def upsample_hv(input : Slice(Int16), in_near : Slice(Int16), in_far : Slice(Int16),
                      scratch_space : Slice(Int16), output : Slice(Int16)) : Nil
        upsample_vertical(input, in_near, in_far, scratch_space)

        scratch_half = scratch_space.size // 2
        output_half = output.size // 2

        upsample_horizontal(scratch_space[0, scratch_half], output[0, output_half])
        upsample_horizontal(scratch_space[scratch_half, scratch_half], output[output_half, output_half])
      end

      # Per-MCU upsampling orchestration — port of worker.upsample.
      # Handles vertical carry-over across MCU boundaries. `fancy` is
      # false at 1/8 scaling (one IDCT sample per block edge): libjpeg
      # disables the triangle filter there (jdsample.c: jdmainct cannot
      # provide context rows when min_DCT_scaled_size is 1) and uses
      # plain replication, which needs no carry-over.
      def upsample(component : Components, mcu_height : Int32, i : Int32,
                   upsampler_scratch_space : Slice(Int16),
                   has_vertical_sample : Bool, fancy : Bool = true) : Nil
        case component.sample_ratio
        in SampleRatios::V, SampleRatios::HV
          unless fancy
            box_upsample_v_hv(component)
            return
          end

          # Upsampling the last MCU row needs the next MCU's first row,
          # which is not decoded yet: carry coefficients over and finish
          # the previous row when the next MCU arrives.
          dest_start = 0
          stride_bytes_written = component.width_stride * component.sample_ratio.sample

          if i > 0
            # Handle the last MCU of the previous row.
            stride = component.width_stride
            dest = component.first_row_upsample_dest[0, stride_bytes_written]

            row = component.row
            row_up = component.row_up
            row_down = component.raw_coeff[0, stride]

            run_upsampler(component, row, row_up, row_down, upsampler_scratch_space, dest)
          end

          upsample_row = true

          stride = component.width_stride * component.vertical_sample
          stop_offset = component.raw_coeff.size // component.width_stride

          pos = 0
          while pos < stop_offset
            curr_row = component.raw_coeff[pos * component.width_stride, component.width_stride]
            row_up = EMPTY
            row_down = EMPTY

            # Order of branches matters.
            if i == 0 && pos == 0
              # First IMAGE row: row_up mirrors the current row.
              row_up = component.raw_coeff[pos * stride, stride]
              row_down = component.raw_coeff[(pos + 1) * stride, stride]
            elsif i > 0 && pos == 0
              # First row of a new MCU: previous row was carried over.
              row_up = component.row
              row_down = component.raw_coeff[(pos + 1) * stride, stride]
            elsif i == mcu_height - 1 && pos == stop_offset - 1
              # Last IMAGE row.
              row_up = component.raw_coeff[(pos - 1) * stride, stride]
              row_down = component.raw_coeff[pos * stride, stride]
            elsif pos > 0 && pos < stop_offset - 1
              row_up = component.raw_coeff[(pos - 1) * stride, stride]
              row_down = component.raw_coeff[(pos + 1) * stride, stride]
            elsif pos == stop_offset - 1
              # Last MCU in a row: save rows for the next MCU's upsampling.
              prev_row = component.raw_coeff[(pos - 1) * stride, stride]
              component.row_up.copy_from(prev_row)
              component.row.copy_from(curr_row)
              upsample_row = false
            else
              raise "unreachable upsampling state"
            end

            if upsample_row
              dest = component.upsample_dest[dest_start, stride_bytes_written]
              dest_start += stride_bytes_written
              run_upsampler(component, curr_row, row_up, row_down, upsampler_scratch_space, dest)
            end

            pos += 1
          end
        in SampleRatios::H
          unless fancy
            # Replication without context rows.
            raw_coeff = component.raw_coeff
            dest_coeff = component.upsample_dest
            row_stride = component.width_stride
            pos = 0
            while pos * row_stride < raw_coeff.size
              upsample_horizontal_box(raw_coeff[pos * row_stride, row_stride],
                dest_coeff[pos * row_stride * 2, row_stride * 2])
              pos += 1
            end
            return
          end

          if has_vertical_sample
            # Save the last MCU row for boundary handling when some other
            # component is vertically sampled (misaligned factors).
            length = component.first_row_upsample_dest.size
            source = component.upsample_dest[component.upsample_dest.size - length, length]
            component.first_row_upsample_dest.copy_from(source)
          end
          # Upsample each row.
          raw_coeff = component.raw_coeff
          dest_coeff = component.upsample_dest
          row_stride = component.width_stride
          pos = 0
          while pos * row_stride < raw_coeff.size
            run_upsampler(component, raw_coeff[pos * row_stride, row_stride],
                          EMPTY, EMPTY, EMPTY,
                          dest_coeff[pos * row_stride * 2, row_stride * 2])
            pos += 1
          end
        in SampleRatios::None
          # nothing
        end
      end

      # Vertical (and, for HV, horizontal) replication — libjpeg
      # h1v2_upsample/h2v2_upsample: every input row is emitted twice,
      # and for HV every input sample twice as well.
      private def box_upsample_v_hv(component : Components) : Nil
        raw = component.raw_coeff
        stride = component.width_stride
        dest = component.upsample_dest
        sample = component.sample_ratio.sample
        horizontal = component.sample_ratio == SampleRatios::HV

        rows = raw.size // stride
        pos = 0
        rows.times do
          row = raw[pos, stride]
          # Offset of this input row's output row pair.
          d = pos * sample
          if horizontal
            out_len = stride * 2
            upsample_horizontal_box(row, dest[d, out_len])
            dest[d + out_len, out_len].copy_from(dest[d, out_len])
          else
            dest[d, stride].copy_from(row)
            dest[d + stride, stride].copy_from(row)
          end
          pos += stride
        end
      end

      # Dispatch to the upsampling routine chosen by the sample ratio.
      private def run_upsampler(component : Components, curr_row : Slice(Int16),
                                row_up : Slice(Int16), row_down : Slice(Int16),
                                scratch : Slice(Int16), dest : Slice(Int16)) : Nil
        case component.sample_ratio
        in SampleRatios::H
          upsample_horizontal(curr_row, dest)
        in SampleRatios::V
          upsample_vertical(curr_row, row_up, row_down, dest)
        in SampleRatios::HV
          upsample_hv(curr_row, row_up, row_down, scratch, dest)
        in SampleRatios::None
          # never selected
        end
      end
    end
  end
end
