# Entry points for the JPEG codec.

module Images
  module JPEG
    # Decode a JPEG to an RGBA8 frame; nil = undecodable.
    # When `max_w`/`max_h` are given, the decoder may produce a smaller
    # frame (1/2, 1/4 or 1/8 of the dimensions, box-averaged) instead of
    # the full-resolution image.
    def self.decode(bytes : Bytes, max_w : Int32? = nil, max_h : Int32? = nil) : Frame?
      decoder = JpegDecoder.new(bytes)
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

      decoder.scale = scale
      rgba = decoder.decode
      Frame.new(width: decoder.width_out, height: decoder.height_out, rgba: rgba)
    rescue ex : DecodeError
      nil
    end

    # Header-only size probe; nil = unknown.
    def self.probe(bytes : Bytes) : Size?
      decoder = JpegDecoder.new(bytes)
      decoder.decode_headers
      Size.new(width: decoder.width, height: decoder.height, format: :jpeg)
    rescue ex : DecodeError
      nil
    end
  end
end
