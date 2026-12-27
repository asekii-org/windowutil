module WindowUtil
  class Window
    # Describes how a window looks, independent of its role.
    struct Style
      getter background : Color
      getter radius : Float64
      getter shadow : Shadow?
      getter? blur : Bool

      # Creates a style. *background* accepts a `Color` or a `0xRRGGBBAA` value,
      # *radius* is the corner radius in logical units. *blur* blurs what lies
      # behind a translucent background.
      #
      # Shadow and blur are left out where the compositor does not support them.
      def initialize(background : Color | Int = Color.new(0xffffffff_u32), radius : Number = 0,
                     @shadow : Shadow? = nil, @blur : Bool = false)
        raise ArgumentError.new("radius must not be negative") if radius < 0
        @background = background.is_a?(Color) ? background : Color.new(background)
        @radius = radius.to_f64
      end
    end
  end
end
