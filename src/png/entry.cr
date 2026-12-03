# Entry points for the PNG codec.

module Images
  module PNG
    # Decode a PNG to an RGBA8 frame; nil = undecodable. When
    # `max_w`/`max_h` are given, the result may be a 1/2, 1/4 or 1/8
    # box-averaged frame (same semantics as the JPEG codec).
    def self.decode(bytes : Bytes, max_w : Int32? = nil,
                    max_h : Int32? = nil) : Frame?
      decoder = Decoder.new(bytes)
      decoder.decode_headers

      scale = 1
      if max_w || max_h
        while scale < 8
          w_ok = max_w ? (decoder.width + scale - 1) // scale <= max_w : true
          h_ok = max_h ? (decoder.height + scale - 1) // scale <= max_h : true
          break if w_ok && h_ok
          scale *= 2
        end
      end

      rgba = decoder.decode(scale)
      Frame.new(width: decoder.width_out, height: decoder.height_out, rgba: rgba)
    rescue ex : DecodeError
      nil
    end

    # Scaled decode bounded BELOW: the largest 1/2..1/8 step whose output
    # still covers min_w×min_h; falls to the full frame when even the
    # full size is smaller than the box.
    def self.decode_at_least(bytes : Bytes, min_w : Int32,
                             min_h : Int32) : Frame?
      decoder = Decoder.new(bytes)
      decoder.decode_headers

      scale = 8
      while scale > 1 &&
            ((decoder.width + scale - 1) // scale < min_w ||
             (decoder.height + scale - 1) // scale < min_h)
        scale //= 2
      end

      rgba = decoder.decode(scale)
      Frame.new(width: decoder.width_out, height: decoder.height_out, rgba: rgba)
    rescue ex : DecodeError
      nil
    end

    # Header-only size probe; nil = unknown.
    def self.probe(bytes : Bytes) : Size?
      decoder = Decoder.new(bytes)
      decoder.decode_headers
      Size.new(width: decoder.width, height: decoder.height, format: :png)
    rescue ex : DecodeError
      nil
    end
  end
end
