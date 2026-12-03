# PNG decoder — pure Crystal, zero C dependencies. Chunk/CRC parsing,
# zlib+DEFLATE via Inflate (src/png/inflate.cr), unfiltering, Adam7
# interlace and expansion to RGBA8. Scaled decode box-averages the
# frame (PNG's DEFLATE stage cannot be skipped).
#
# Entry points:
#   Images::PNG.decode(bytes)            -> Images::Frame? (RGBA8)
#   Images::PNG.decode(bytes, max_w, max_h) -> scaled (1/2, 1/4, 1/8)
#   Images::PNG.decode_at_least(bytes, min_w, min_h)
#   Images::PNG.probe(bytes)             -> Images::Size?
module Images
  module PNG
    SIGNATURE = Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    # Adam7 pass parameters: {x0, y0, dx, dy} (libpng/stb_image table).
    ADAM7 = {
      {0, 0, 8, 8}, {4, 0, 8, 8}, {0, 4, 4, 8}, {2, 0, 4, 4},
      {0, 2, 2, 4}, {1, 0, 2, 2}, {0, 1, 1, 2},
    }

    enum ColorType
      Gray = 0
      RGB = 2
      Indexed = 3
      GrayAlpha = 4
      RGBA = 6

      def channels : Int32
        case self
        in Gray, Indexed then 1
        in RGB          then 3
        in GrayAlpha    then 2
        in RGBA         then 4
        end
      end
    end

    class Decoder
      getter width : Int32 = 0
      getter height : Int32 = 0
      getter bit_depth : Int32 = 0
      getter color_type : ColorType = ColorType::Gray
      getter? interlaced : Bool = false

      # Output size of the last #decode call (post scale).
      getter width_out : Int32 = 0
      getter height_out : Int32 = 0

      @palette : Bytes = Bytes.new(0) # RGB triplets
      @trns_idx : Array(UInt8)? = nil
      @trns_gray : Int32? = nil
      @trns_rgb : {Int32, Int32, Int32}? = nil
      @idat_parts = [] of Bytes
      @headers_done = false

      def initialize(@data : Bytes)
      end

      # Parse chunks up to (and including) IEND or end of data. Tolerates
      # truncation after the header so #probe stays useful; #decode
      # requires IDAT data to be present and CRCs to match.
      def decode_headers : Nil
        return if @headers_done
        d = @data
        raise DecodeError.new("png: too small") if d.size < 8
        8.times do |i|
          raise DecodeError.new("png: bad signature") if d[i] != SIGNATURE[i]
        end

        pos = 8
        seen_ihdr = false
        while pos + 12 <= d.size
          len = u32be(d, pos).to_i32
          type_pos = pos + 4
          data_end = type_pos + 4 + len
          raise DecodeError.new("png: chunk overruns file") if data_end + 4 > d.size

          crc = u32be(d, data_end)
          want = Checksums.crc32(d[type_pos, 4 + len])
          raise DecodeError.new("png: CRC mismatch") if crc != want

          case String.new(d[type_pos, 4])
          when "IHDR"
            raise DecodeError.new("png: repeated IHDR") if seen_ihdr
            seen_ihdr = true
            parse_ihdr(d, type_pos + 4, len)
          when "PLTE"
            raise DecodeError.new("png: bad PLTE size") if len % 3 != 0 || len > 768
            @palette = d[type_pos + 4, len].dup
          when "tRNS"
            parse_trns(d, type_pos + 4, len)
          when "IDAT"
            raise DecodeError.new("png: IDAT before IHDR") unless seen_ihdr
            @idat_parts << d[type_pos + 4, len]
          when "IEND"
            pos = d.size
            break
          end
          pos = data_end + 4
        end

        raise DecodeError.new("png: no IHDR") unless seen_ihdr
        @headers_done = true
      end

      # Decode to an RGBA8 frame (box-averaged by `scale` ∈ {1,2,4,8}).
      def decode(scale : Int32 = 1) : Bytes
        decode_headers
        raise DecodeError.new("png: no image data") if @idat_parts.empty?

        raw_size = expected_raw_size
        idat = concat_idat
        raise DecodeError.new("png: bad zlib header") if idat.size < 6
        cmf = idat[0]
        flg = idat[1]
        raise DecodeError.new("png: bad zlib method") if (cmf & 0x0F) != 8
        raise DecodeError.new("png: preset dictionary") if (flg & 0x20) != 0
        raise DecodeError.new("png: bad zlib header check") if
          ((cmf.to_u32 << 8) | flg) % 31 != 0

        raw = Inflate.inflate(idat[2, idat.size - 6], hint: raw_size,
                              max_out: raw_size)
        raise DecodeError.new("png: decoded size mismatch") if raw.size != raw_size

        want_adler = u32be(idat, idat.size - 4)
        raise DecodeError.new("png: adler32 mismatch") if
          Checksums.adler32(raw) != want_adler

        rgba = expand(raw)

        if scale > 1
          rgba, w, h = Scale.box_average(rgba, width, height, scale)
          @width_out = w
          @height_out = h
          rgba
        else
          @width_out = width
          @height_out = height
          rgba
        end
      end

      # --- Internals -------------------------------------------------------

      private def parse_ihdr(d : Bytes, off : Int32, len : Int32) : Nil
        raise DecodeError.new("png: bad IHDR") if len != 13
        @width = u32be(d, off).to_i32
        @height = u32be(d, off + 4).to_i32
        @bit_depth = d[off + 8].to_i32
        @color_type = ColorType.from_value?(d[off + 9].to_i32) ||
                      raise(DecodeError.new("png: bad color type"))
        raise DecodeError.new("png: bad compression") if d[off + 10] != 0
        raise DecodeError.new("png: bad filter method") if d[off + 11] != 0
        @interlaced = d[off + 12] == 1

        raise DecodeError.new("png: zero dimension") if width < 1 || height < 1
        raise DecodeError.new("png: image too large") if
          width.to_i64 * height * 4 > Int32::MAX

        valid_depth = case color_type
        in ColorType::Gray                  then {1, 2, 4, 8, 16}
        in ColorType::RGB, ColorType::GrayAlpha, ColorType::RGBA then {8, 16}
        in ColorType::Indexed               then {1, 2, 4, 8}
        end
        unless valid_depth.includes?(bit_depth)
          raise DecodeError.new("png: bad bit depth #{bit_depth}")
        end
      end

      private def parse_trns(d : Bytes, off : Int32, len : Int32) : Nil
        case color_type
        in .indexed?
          entries = @palette.size // 3
          raise DecodeError.new("png: bad tRNS") if len > entries
          idx = Array.new(entries, 255_u8)
          len.times { |i| idx[i] = d[off + i] }
          @trns_idx = idx
        in .gray?
          raise DecodeError.new("png: bad tRNS") if len != 2
          @trns_gray = (d[off].to_i32 << 8) | d[off + 1]
        in .rgb?
          raise DecodeError.new("png: bad tRNS") if len != 6
          @trns_rgb = {
            (d[off].to_i32 << 8) | d[off + 1],
            (d[off + 2].to_i32 << 8) | d[off + 3],
            (d[off + 4].to_i32 << 8) | d[off + 5],
          }
        in .gray_alpha?, .rgba?
          raise DecodeError.new("png: tRNS not allowed here")
        end
      end

      private def concat_idat : Bytes
        # Single-chunk streams (the common encoder output) skip the
        # copy entirely and hand the source slice straight to inflate.
        return @idat_parts[0] if @idat_parts.size == 1
        total = @idat_parts.sum(&.size)
        buf = Bytes.new(total)
        pos = 0
        @idat_parts.each do |part|
          buf[pos, part.size].copy_from(part)
          pos += part.size
        end
        buf
      end

      def row_bytes(w : Int32) : Int32
        (w * color_type.channels * bit_depth + 7) >> 3
      end

      private def bpp : Int32
        (color_type.channels * bit_depth + 7) >> 3
      end

      private def expected_raw_size : Int32
        if interlaced?
          total = 0
          ADAM7.each do |(x0, y0, dx, dy)|
            pw = (width - x0 + dx - 1) // dx
            ph = (height - y0 + dy - 1) // dy
            next if pw == 0 || ph == 0
            total += ph * (row_bytes(pw) + 1)
          end
          total
        else
          height * (row_bytes(width) + 1)
        end
      end

      private def expand(raw : Bytes) : Bytes
        rgba = Bytes.new(width * height * 4)
        expander = Expander.new(color_type, bit_depth, @palette, @trns_idx,
                                @trns_gray, @trns_rgb)
        if interlaced?
          off = 0
          ADAM7.each do |(x0, y0, dx, dy)|
            pw = (width - x0 + dx - 1) // dx
            ph = (height - y0 + dy - 1) // dy
            next if pw == 0 || ph == 0
            rb = row_bytes(pw)
            raw_len = ph * (rb + 1)
            slice = raw[off, raw_len]
            Filters.unfilter!(slice, rb, ph, bpp)
            expander.pass(raw, off, rgba, pw, ph, x0, y0, dx, dy, width, rb)
            off += raw_len
          end
        else
          rb = row_bytes(width)
          raw_len = height * (rb + 1)
          Filters.unfilter!(raw[0, raw_len], rb, height, bpp)
          expander.pass(raw, 0, rgba, width, height, 0, 0, 1, 1, width, rb)
        end
        rgba
      end

      private def u32be(d : Bytes, off : Int32) : UInt32
        (d[off].to_u32 << 24) | (d[off + 1].to_u32 << 16) |
          (d[off + 2].to_u32 << 8) | d[off + 3].to_u32
      end
    end
  end
end

require "./checksums"
require "./inflate"
require "./filters"
require "./expand"
require "../scale"
require "./entry"
