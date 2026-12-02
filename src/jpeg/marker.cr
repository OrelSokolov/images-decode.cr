# JPEG markers (ITU-T T.81 Table B.1) — port of zune-jpeg marker.rs.
# SOF/APP/RST carry their discriminator in the raw marker byte; callers
# that need it keep the byte alongside the parsed enum.

module Images
  module JPEG
    enum Marker
      SOF0 = 0xC0 # Baseline DCT (Huffman)
      SOF1 = 0xC1 # Extended sequential DCT (Huffman)
      SOF2 = 0xC2 # Progressive DCT (Huffman)
      DHT  = 0xC4 # Define Huffman table(s)
      DAC  = 0xCC # Define arithmetic coding conditioning(s)
      RST0 = 0xD0
      RST1 = 0xD1
      RST2 = 0xD2
      RST3 = 0xD3
      RST4 = 0xD4
      RST5 = 0xD5
      RST6 = 0xD6
      RST7 = 0xD7
      SOI  = 0xD8
      EOI  = 0xD9
      SOS  = 0xDA
      DQT  = 0xDB
      DNL  = 0xDC
      DRI  = 0xDD
      APP0 = 0xE0
      APP1 = 0xE1
      APP2 = 0xE2
      APP14 = 0xEE
      COM  = 0xFE

      def self.from_u8(n : UInt8) : Marker?
        case n
        when 0xFE then COM
        when 0xC0 then SOF0
        when 0xC1 then SOF1
        when 0xC2 then SOF2
        when 0xC4 then DHT
        when 0xCC then DAC
        when 0xD0 then RST0
        when 0xD1 then RST1
        when 0xD2 then RST2
        when 0xD3 then RST3
        when 0xD4 then RST4
        when 0xD5 then RST5
        when 0xD6 then RST6
        when 0xD7 then RST7
        when 0xD8 then SOI
        when 0xD9 then EOI
        when 0xDA then SOS
        when 0xDB then DQT
        when 0xDC then DNL
        when 0xDD then DRI
        when 0xE0 then APP0
        when 0xE1 then APP1
        when 0xE2 then APP2
        when 0xEE then APP14
        else          nil
        end
      end

      def rst? : Bool
        value >= 0xD0 && value <= 0xD7
      end

      def sof? : Bool
        value >= 0xC0 && value <= 0xCF && value != 0xC4 && value != 0xCC
      end
    end
  end
end
