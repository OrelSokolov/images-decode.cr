# Shared scaled-decode helper: s×s box-average of an RGBA8 frame
# (straight-alpha channels averaged independently). Used by codecs
# whose entropy stage cannot be skipped (PNG, QOI, BMP, GIF); the JPEG
# codec averages in component space instead.
module Images
  module Scale
    # Returns {rgba, out_w, out_h} averaged by `s` (s ∈ {1,2,4,8}).
    def self.box_average(rgba : Bytes, w : Int32, h : Int32,
                         s : Int32) : {Bytes, Int32, Int32}
      return {rgba, w, h} if s <= 1
      ow = (w + s - 1) // s
      oh = (h + s - 1) // s
      out = Bytes.new(ow * oh * 4)
      oy = 0
      while oy < oh
        y0 = oy * s
        y1 = {y0 + s, h}.min
        ox = 0
        while ox < ow
          x0 = ox * s
          x1 = {x0 + s, w}.min
          sr = 0_i64; sg = 0_i64; sb = 0_i64; sa = 0_i64
          y = y0
          while y < y1
            row = (y * w + x0) * 4
            x = x0
            while x < x1
              i = row + (x - x0) * 4
              sr += rgba[i]
              sg += rgba[i + 1]
              sb += rgba[i + 2]
              sa += rgba[i + 3]
              x += 1
            end
            y += 1
          end
          cnt = (y1 - y0) * (x1 - x0)
          o = (oy * ow + ox) * 4
          out[o] = ((sr + cnt // 2) // cnt).to_u8
          out[o + 1] = ((sg + cnt // 2) // cnt).to_u8
          out[o + 2] = ((sb + cnt // 2) // cnt).to_u8
          out[o + 3] = ((sa + cnt // 2) // cnt).to_u8
          ox += 1
        end
        oy += 1
      end
      {out, ow, oh}
    end
  end
end
