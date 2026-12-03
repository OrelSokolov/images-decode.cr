# GIF decoder — first-frame decode to RGBA8. LZW (code sizes 3..11,
# clear/EOI), global/local palettes, transparency via the Graphic
# Control Extension, Adam-style 4-pass row interlacing. Pure Crystal.
#
# `decode` composites the FIRST frame onto a transparent canvas of the
# logical screen size (animation is out of scope).
#
# Entry points:
#   Images::GIF.decode(bytes)                -> Images::Frame? (RGBA8)
#   Images::GIF.decode(bytes, max_w, max_h)  -> scaled (1/2, 1/4, 1/8)
#   Images::GIF.probe(bytes)                 -> Images::Size?
module Images
  module GIF
    # Interlace pass parameters: {row start, step}.
    INTERLACE = {0, 8, 4, 8, 2, 4, 1, 2}

    class Decoder
      getter width : Int32 = 0
      getter height : Int32 = 0
      getter width_out : Int32 = 0
      getter height_out : Int32 = 0

      @global_palette : Bytes = Bytes.new(0) # RGB triplets
      @headers_done = false

      def initialize(@data : Bytes)
      end

      def decode_headers : Nil
        return if @headers_done
        d = @data
        raise DecodeError.new("gif: too small") if d.size < 13
        magic = String.new(d[0, 6])
        raise DecodeError.new("gif: bad magic") unless magic.starts_with?("GIF8")

        @width = u16le(d, 6)
        @height = u16le(d, 8)
        raise DecodeError.new("gif: zero dimension") if width < 1 || height < 1
        raise DecodeError.new("gif: image too large") if
          width.to_i64 * height * 4 > Int32::MAX

        packed = d[10]
        if packed & 0x80 != 0
          size = 2 << (packed & 0x07)
          raise DecodeError.new("gif: truncated global palette") if 13 + size * 3 > d.size
          @global_palette = d[13, size * 3].dup
        end
        @headers_done = true
      end

      def decode(scale : Int32 = 1) : Bytes
        decode_headers
        rgba = Bytes.new(width * height * 4) # transparent canvas

        pos = @global_palette.size > 0 ? 13 + @global_palette.size : 13
        transparent_index = -1
        found = false

        # Scan for the first image descriptor; GCE blocks on the way
        # carry the transparency index.
        d = @data
        while pos < d.size
          b = d[pos]
          case b
          when 0x21 # extension
            label = d[pos + 1]?
            raise DecodeError.new("gif: truncated extension") unless label
            pos += 2
            if label == 0xF9 # graphic control
              raise DecodeError.new("gif: truncated GCE") if pos + 6 > d.size
              block_size = d[pos]
              raise DecodeError.new("gif: bad GCE") if block_size < 4
              flags = d[pos + 1]
              transparent_index = d[pos + 4].to_i32 if flags & 1 == 1
              pos += 1 + block_size
              # Sub-blocks: GCE is one block + terminator.
              pos += 1
            else
              pos = skip_sub_blocks(d, pos)
            end
          when 0x2C # image descriptor
            raise DecodeError.new("gif: truncated image descriptor") if pos + 10 > d.size
            left = u16le(d, pos + 1)
            top = u16le(d, pos + 3)
            fw = u16le(d, pos + 5)
            fh = u16le(d, pos + 7)
            packed = d[pos + 9]
            pos += 10
            interlaced = packed & 0x40 != 0
            palette = @global_palette
            if packed & 0x80 != 0
              psize = 2 << (packed & 0x07)
              raise DecodeError.new("gif: truncated local palette") if pos + psize * 3 > d.size
              palette = d[pos, psize * 3].dup
              pos += psize * 3
            end

            raise DecodeError.new("gif: no palette") if palette.size == 0
            raise DecodeError.new("gif: bad frame dims") if fw < 1 || fh < 1

            # LZW data: min code size byte + sub-blocks.
            raise DecodeError.new("gif: truncated LZW header") if pos >= d.size
            min_code_size = d[pos].to_i32
            pos += 1
            data, pos = collect_sub_blocks(d, pos)

            indices = Lzw.decode(data, min_code_size, fw * fh)
            raise DecodeError.new("gif: bad LZW output size") if indices.size < fw * fh

            composite(rgba, indices, palette, left, top, fw, fh,
                      interlaced, transparent_index)
            found = true
            break
          when 0x3B # trailer
            break
          else
            raise DecodeError.new("gif: bad block 0x#{b.to_s(16)}")
          end
        end

        raise DecodeError.new("gif: no image data") unless found

        if scale > 1
          rgba, w, h = Images::Scale.box_average(rgba, width, height, scale)
          @width_out = w
          @height_out = h
          rgba
        else
          @width_out = width
          @height_out = height
          rgba
        end
      end

      # --- Internals ---------------------------------------------------------

      private def composite(rgba : Bytes, indices : Bytes, palette : Bytes,
                            left : Int32, top : Int32, fw : Int32, fh : Int32,
                            interlaced : Bool, transparent : Int32) : Nil
        outp = rgba.to_unsafe
        pal = palette.to_unsafe
        pal_size = palette.size // 3
        # Clip the frame to the canvas.
        x0 = {left, 0}.max
        y0 = {top, 0}.max
        x1 = {left + fw, width}.min
        y1 = {top + fh, height}.min
        return if x1 <= x0 || y1 <= y0

        if interlaced
          # Four passes fill the frame rows in interlace order.
          row = 0
          k = 0
          i = 0
          INTERLACE.each_slice(2) do |pass|
            start, step = pass[0], pass[1]
            y = start
            while y < fh
              if top + y >= y0 && top + y < y1
                x = x0
                while x < x1
                  v = indices[(row)*fw + (x - left)].to_i32
                  write_pixel(outp, (top + y) * width + x, pal, pal_size, v,
                              transparent)
                  i += 1
                  x += 1
                end
              end
              row += 1
              y += step
            end
          end
        else
          k = 0
          (y0...y1).each do |y|
            (x0...x1).each do |x|
              v = indices[(y - top) * fw + (x - left)].to_i32
              write_pixel(outp, y * width + x, pal, pal_size, v, transparent)
            end
          end
        end
      end

      @[AlwaysInline]
      private def write_pixel(outp : Pointer(UInt8), di : Int32,
                              pal : Pointer(UInt8), pal_size : Int32,
                              v : Int32, transparent : Int32) : Nil
        if v < pal_size
          o = di &* 4
          p = v &* 3
          outp[o] = pal[p]
          outp[o &+ 1] = pal[p &+ 1]
          outp[o &+ 2] = pal[p &+ 2]
          # PIL semantics: a transparent index keeps the palette color
          # with alpha 0.
          outp[o &+ 3] = v == transparent ? 0_u8 : 255_u8
        else
          # Out-of-range index: undefined by the spec; keep transparent.
        end
      end

      private def skip_sub_blocks(d : Bytes, pos0 : Int32) : Int32
        pos = pos0
        while pos < d.size
          n = d[pos].to_i32
          pos += 1
          raise DecodeError.new("gif: truncated sub-block") if pos + n > d.size
          break if n == 0
          pos += n
        end
        pos
      end

      private def collect_sub_blocks(d : Bytes, pos0 : Int32) : {Bytes, Int32}
        io = IO::Memory.new
        pos = pos0
        while pos < d.size
          n = d[pos].to_i32
          pos += 1
          raise DecodeError.new("gif: truncated sub-block") if pos + n > d.size
          break if n == 0
          io.write(d[pos, n])
          pos += n
        end
        {io.to_slice, pos}
      end

      private def u16le(d : Bytes, off : Int32) : Int32
        d[off].to_i32 | (d[off + 1].to_i32 << 8)
      end

      # --- LZW ---------------------------------------------------------------

      # GIF-flavour LZW (no early change): codes are read LSB-first,
      # the table grows one entry per emitted code, and the code size
      # bumps when the table size reaches 1 << code_size.
      module Lzw
        MAX_CODES = 4096

        def self.decode(data : Bytes, min_code_size : Int32,
                        expected : Int32) : Bytes
          raise DecodeError.new("gif: bad code size") if min_code_size < 2 || min_code_size > 11
          clear = 1 << min_code_size
          eoi = clear + 1

          # Root entries: prefixes point nowhere, suffix = index.
          roots = 1 << min_code_size
          prefixes = Slice(Int32).new(MAX_CODES, 0)
          suffixes = Slice(UInt8).new(MAX_CODES, 0_u8)
          roots.times do |i|
            prefixes[i] = -1
            suffixes[i] = i.to_u8
          end
          prefixes[clear] = -1
          suffixes[clear] = 0_u8
          prefixes[eoi] = -1
          suffixes[eoi] = 0_u8
          table_size = eoi + 1

          out = Bytes.new(expected + 4096) # slack; truncated streams copy less
          out_pos = 0
          dp = data.to_unsafe
          size = data.size
          bit_pos = 0
          code_size = min_code_size + 1
          prev = -1

          # Raw pointers for the hot chain-walk/emit loops (no bounds
          # checks; the table and output slack are pre-sized above).
          pp = prefixes.to_unsafe
          sp = suffixes.to_unsafe
          op = out.to_unsafe
          stack = Slice(UInt8).new(4096, 0_u8)
          stk = stack.to_unsafe

          while out_pos < expected
            # Read the next code (LSB-first); the last code may sit in
            # the final 1-3 bytes of the stream.
            byte_i = bit_pos >> 3
            break if byte_i >= size
            acc = dp[byte_i].to_u32
            acc |= dp[byte_i + 1].to_u32 << 8 if byte_i + 1 < size
            acc |= dp[byte_i + 2].to_u32 << 16 if byte_i + 2 < size
            acc |= dp[byte_i + 3].to_u32 << 24 if byte_i + 3 < size
            code = ((acc >> (bit_pos & 7)) & ((1_u32 << code_size) - 1)).to_i32
            bit_pos += code_size

            if code == clear
              table_size = eoi + 1
              code_size = min_code_size + 1
              prev = -1
              next
            elsif code == eoi
              break
            end

            # Build the string for `code`, tracking its first byte.
            extra = 0
            if code < table_size
              entry = code
            else
              # KwKwK case: string(prev) + first(string(prev)) — one
              # byte longer than the chain walk of prev.
              entry = prev
              extra = 1
              if prev < 0
                raise DecodeError.new("gif: bad LZW code")
              end
            end

            # Walk the chain into the stack.
            n = 0
            node = entry
            while node >= 0 && n < MAX_CODES
              stk[n] = sp[node]
              n += 1
              node = pp[node]
            end
            if node != -1
              raise DecodeError.new("gif: LZW chain too long")
            end
            first_char = stk[n - 1]

            # Emit (stack is reversed).
            emit = n
            while emit > 0 && out_pos < out.size
              op[out_pos] = stk[emit - 1]
              out_pos += 1
              emit -= 1
            end
            if extra == 1 && out_pos < out.size
              op[out_pos] = first_char
              out_pos += 1
            end

            if prev >= 0 && table_size < MAX_CODES
              pp[table_size] = prev
              sp[table_size] = first_char
              table_size += 1
              if table_size == (1 << code_size) && code_size < 12
                code_size += 1
              end
            end
            prev = code
          end

          out[0, out_pos]
        end
      end
    end
  end
end

require "./entry"
