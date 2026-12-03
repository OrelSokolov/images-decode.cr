# PNG scanline unfiltering (PNG spec §6, "Filter type 0–4"), in place on
# raw pointers. Each scanline in `raw` is `[filter byte][row_bytes of
# data]`; rows are laid out contiguously. The first row is unfiltered
# with a zero row above it.
module Images
  module PNG
    module Filters
      def self.unfilter!(raw : Bytes, row_bytes : Int32, rows : Int32,
                         bpp : Int32) : Nil
        ptr = raw.to_unsafe
        prev = Pointer(UInt8).null
        rows.times do
          filter = ptr[0]
          row = ptr + 1
          case filter
          when 0 then nil # None
          when 1 then sub!(row, row_bytes, bpp)
          when 2 then up!(row, prev, row_bytes)
          when 3 then average!(row, prev, row_bytes, bpp)
          when 4 then paeth!(row, prev, row_bytes, bpp)
          else
            raise DecodeError.new("png: bad filter type #{filter}")
          end
          prev = row
          ptr += row_bytes + 1
        end
      end

      private def self.sub!(row : Pointer(UInt8), n : Int32, bpp : Int32) : Nil
        i = bpp
        while i < n
          row[i] = row[i] &+ row[i - bpp]
          i += 1
        end
      end

      private def self.up!(row : Pointer(UInt8), prev : Pointer(UInt8),
                           n : Int32) : Nil
        if prev.null?
          # No-op: x + 0.
        else
          i = 0
          while i < n
            row[i] = row[i] &+ prev[i]
            i += 1
          end
        end
      end

      private def self.average!(row : Pointer(UInt8), prev : Pointer(UInt8),
                                n : Int32, bpp : Int32) : Nil
        i = 0
        while i < n
          a = i >= bpp ? row[i - bpp].to_u16 : 0_u16
          b = prev.null? ? 0_u16 : prev[i].to_u16
          row[i] = row[i] &+ ((a &+ b) >> 1).to_u8
          i += 1
        end
      end

      private def self.paeth!(row : Pointer(UInt8), prev : Pointer(UInt8),
                              n : Int32, bpp : Int32) : Nil
        if prev.null?
          # First row: b = c = 0, so the predictor is always `a`.
          i = bpp
          while i < n
            row[i] = row[i] &+ row[i - bpp]
            i &+= 1
          end
          return
        end
        i = 0
        while i < n
          a = i >= bpp ? row[i - bpp].to_i32 : 0
          b = prev[i].to_i32
          c = i >= bpp ? prev[i - bpp].to_i32 : 0
          # |p-a| == |b-c|, |p-b| == |a-c|, |p-c| == |a+b-2c|.
          pa = (b - c).abs
          pb = (a - c).abs
          pc = (a + b - 2 * c).abs
          pred = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
          row[i] = row[i] &+ pred.to_u8
          i &+= 1
        end
      end
    end
  end
end
