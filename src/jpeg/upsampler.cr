# Bi-linear ("triangle filter") upsampling — port of zune-jpeg
# upsampler.rs + upsampler/scalar.rs + worker.upsample (libjpeg-turbo
# fancy upsampling): each output pixel is (3*A+B)/4.

module Images
  module JPEG
    module Upsampler
      extend self

      # Horizontal: output length is 2× input length.
      def upsample_horizontal(input : Slice(Int16), output : Slice(Int16)) : Nil
        output[0] = input[0]
        output[1] = (input[0] &* 3 &+ input[1] &+ 2) >> 2

        i = 1
        out_i = 2
        while i < input.size - 1
          sample = input[i] &* 3 &+ 2
          output[out_i] = (sample &+ input[i - 1]) >> 2
          output[out_i + 1] = (sample &+ input[i + 1]) >> 2
          i += 1
          out_i += 2
        end

        i_last = input[input.size - 2]
        i_last1 = input[input.size - 1]
        output[output.size - 2] = (i_last &* 3 &+ i_last1 &+ 2) >> 2
        output[output.size - 1] = i_last1
      end

      # Vertical: for both output rows the input row carries weight 3;
      # the far neighbor (row above for the top row, row below for the
      # bottom one) carries weight 1.
      def upsample_vertical(input : Slice(Int16), in_near : Slice(Int16),
                             in_far : Slice(Int16), output : Slice(Int16)) : Nil
        middle = output.size // 2
        out_top = output[0, middle]
        out_bottom = output[middle, middle]

        middle.times do |i|
          out_top[i] = ((input[i] &* 3 &+ 2) &+ in_near[i]) >> 2
          out_bottom[i] = ((input[i] &* 3 &+ 2) &+ in_far[i]) >> 2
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
      # Handles vertical carry-over across MCU boundaries.
      def upsample(component : Components, mcu_height : Int32, i : Int32,
                   upsampler_scratch_space : Slice(Int16), has_vertical_sample : Bool) : Nil
        case component.sample_ratio
        in SampleRatios::V, SampleRatios::HV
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
            row_up = Slice(Int16).new(0)
            row_down = Slice(Int16).new(0)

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
                          Slice(Int16).new(0), Slice(Int16).new(0),
                          Slice(Int16).new(0),
                          dest_coeff[pos * row_stride * 2, row_stride * 2])
            pos += 1
          end
        in SampleRatios::None
          # nothing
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
