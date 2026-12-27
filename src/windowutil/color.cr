module WindowUtil
  class Window
    # Represents a color with straight (not premultiplied) alpha.
    struct Color
      TRANSPARENT = new(0_u32)

      getter red : UInt8
      getter green : UInt8
      getter blue : UInt8
      getter alpha : UInt8

      def initialize(@red : UInt8, @green : UInt8, @blue : UInt8, @alpha : UInt8 = 255_u8)
      end

      # Creates a color from a `0xRRGGBBAA` value.
      def self.new(rgba : Int) : self
        value = rgba.to_u32
        new((value >> 24).to_u8!, (value >> 16).to_u8!, (value >> 8).to_u8!, value.to_u8!)
      end

      def opaque? : Bool
        @alpha == 255
      end

      # Returns the premultiplied `0xAARRGGBB` pixel that `Canvas#pixels` stores.
      def to_pixel : UInt32
        alpha = @alpha.to_u32
        (alpha << 24) | (premultiply(@red, alpha) << 16) | (premultiply(@green, alpha) << 8) | premultiply(@blue, alpha)
      end

      private def premultiply(channel : UInt8, alpha : UInt32) : UInt32
        (channel.to_u32 * alpha + 127) // 255
      end
    end
  end
end
