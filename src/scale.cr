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
      src = rgba.to_unsafe
      dst = out.to_unsafe
      oy = 0
      while oy < oh
        y0 = oy * s
        y1 = {y0 + s, h}.min
        rows = y1 - y0
        ox = 0
        while ox < ow
          x0 = ox * s
          x1 = {x0 + s, w}.min
          cnt = rows * (x1 - x0)
          half = cnt // 2
          sr = 0_i64; sg = 0_i64; sb = 0_i64; sa = 0_i64
          # Bounds-checked Slice reads replaced by a raw pointer walk
          # over the s×s sample window.
          y = y0
          while y < y1
            i = (y * w + x0) * 4
            i_end = i + (x1 - x0) * 4
            while i < i_end
              sr += src[i]
              sg += src[i &+ 1]
              sb += src[i &+ 2]
              sa += src[i &+ 3]
              i &+= 4
            end
            y += 1
          end
          o = (oy * ow + ox) * 4
          dst[o] = ((sr + half) // cnt).to_u8
          dst[o &+ 1] = ((sg + half) // cnt).to_u8
          dst[o &+ 2] = ((sb + half) // cnt).to_u8
          dst[o &+ 3] = ((sa + half) // cnt).to_u8
          ox += 1
        end
        oy += 1
      end
      {out, ow, oh}
    end
  end
end
