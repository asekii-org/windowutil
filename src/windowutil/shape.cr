module WindowUtil
  class Window
    # Corner radii of a window in logical units.
    record Corners,
      top_left : Float64 = 0.0,
      top_right : Float64 = 0.0,
      bottom_left : Float64 = 0.0,
      bottom_right : Float64 = 0.0 do
      # Returns equal radii for all four corners.
      def self.all(radius : Number) : Corners
        value = radius.to_f64
        new(value, value, value, value)
      end

      # :nodoc:
      # Share of the pixel centred at *x*, *y* inside a corner of radius *reach*,
      # both measured in pixels from the outer edges of the corner.
      def self.coverage(reach : Float64, x : Float64, y : Float64) : Float64
        (reach - Math.hypot(reach - x, reach - y) + 0.5).clamp(0.0, 1.0)
      end

      # :nodoc:
      # Distance between the edge and the arc of a corner at depth *y*.
      def self.inset(radius : Float64, y : Float64) : Float64
        return 0.0 if y >= radius
        radius - Math.sqrt(radius * radius - (radius - y) * (radius - y))
      end
    end

    # :nodoc:
    # Pixels per logical unit, counted in 120ths like wp_fractional_scale_v1 does.
    record PixelScale, units : UInt32 = 120_u32 do
      UNIT = 120_u32

      def self.whole(factor : Int32) : PixelScale
        new(factor.to_u32 * UNIT)
      end

      def factor : Float64
        @units / UNIT
      end

      # Rounds half up, as the protocol asks for buffer sizes.
      def pixels(length : Int32) : Int32
        {((length.to_i64 * @units + UNIT // 2) // UNIT).to_i32, 1}.max
      end

      # Smallest logical length that is a whole number of pixels.
      def grid : Int32
        (UNIT // UNIT.gcd(@units)).to_i32
      end

      # Snaps a logical position to the pixel boundary at or before it.
      def floor(position : Int32) : Int32
        position // grid * grid
      end

      # Snaps a logical position to the pixel boundary at or after it.
      def ceil(position : Int32) : Int32
        -floor(-position)
      end
    end

    # Sides of a window or an output, such as the ones a `Role::Layer` is
    # anchored to.
    @[Flags]
    enum Sides
      Left
      Right
      Top
      Bottom
    end

    # A rectangle of whole units, such as the physical pixels in `Canvas#damage`.
    record Rect, x : Int32, y : Int32, width : Int32, height : Int32 do
      # Returns the first column after the rectangle.
      def right : Int32
        @x + @width
      end

      # Returns the first row after the rectangle.
      def bottom : Int32
        @y + @height
      end

      # Returns the part shared with *other*, which is `#empty?` if there is none.
      def intersect(other : Rect) : Rect
        left = {@x, other.x}.max
        top = {@y, other.y}.max
        Rect.between(left, top, {left, {right, other.right}.min}.max, {top, {bottom, other.bottom}.min}.max)
      end

      # Returns whether *other* lies completely inside.
      def contains?(other : Rect) : Bool
        @x <= other.x && @y <= other.y && right >= other.right && bottom >= other.bottom
      end

      # :nodoc:
      # Smallest rectangle around both.
      def union(other : Rect) : Rect
        Rect.between({@x, other.x}.min, {@y, other.y}.min, {right, other.right}.max, {bottom, other.bottom}.max)
      end

      # :nodoc:
      def area : Int64
        @width.to_i64 * @height
      end

      # :nodoc:
      def self.between(left : Int32, top : Int32, right : Int32, bottom : Int32) : Rect
        new(left, top, right - left, bottom - top)
      end

      # Returns whether the rectangle covers no pixel.
      def empty? : Bool
        width < 1 || height < 1
      end
    end

    # :nodoc:
    # Outline of a window. Content, shadow and blur all follow this one shape.
    struct Shape
      getter width : Int32
      getter height : Int32
      getter corners : Corners
      # Sides that border on free space instead of a screen edge or neighbor.
      getter free : Sides

      def initialize(@width : Int32, @height : Int32, radius : Float64, @free : Sides)
        reach = {radius, @width / 2, @height / 2}.min
        @corners = Corners.new(
          top_left: @free.left? && @free.top? ? reach : 0.0,
          top_right: @free.right? && @free.top? ? reach : 0.0,
          bottom_left: @free.left? && @free.bottom? ? reach : 0.0,
          bottom_right: @free.right? && @free.bottom? ? reach : 0.0)
      end

      protected def initialize(@width : Int32, @height : Int32, @corners : Corners, @free : Sides)
      end

      # Returns the shape with another size and unchanged corners.
      def resized(width : Int32, height : Int32) : Shape
        Shape.new(width, height, @corners, @free)
      end

      # Returns the share of a pixel that the shape covers. *x* and *y* are the
      # centre of the pixel, in pixels from the top left of the content.
      def coverage(x : Float64, y : Float64, scale : PixelScale) : Float64
        width, height = scale.pixels(@width), scale.pixels(@height)
        return 0.0 if x < 0 || y < 0 || x >= width || y >= height
        right, lower = x > width / 2, y > height / 2
        radius = if lower
                   right ? @corners.bottom_right : @corners.bottom_left
                 else
                   right ? @corners.top_right : @corners.top_left
                 end
        reach = radius * scale.factor
        x = width - x if right
        y = height - y if lower
        return 1.0 if x >= reach || y >= reach
        Corners.coverage(reach, x, y)
      end

      # Yields rectangles that together fill the shape.
      def each_rect(& : Rect ->) : Nil
        top = {@corners.top_left, @corners.top_right}.max.ceil.to_i
        bottom = {@corners.bottom_left, @corners.bottom_right}.max.ceil.to_i
        # Odd heights: both corner rows may claim the middle one.
        bottom = {bottom, @height - top}.min
        top.times do |row|
          rect = row_rect(row, row, @corners.top_left, @corners.top_right)
          yield rect unless rect.empty?
        end
        middle = Rect.new(0, top, @width, @height - top - bottom)
        yield middle unless middle.empty?
        bottom.times do |row|
          rect = row_rect(@height - 1 - row, row, @corners.bottom_left, @corners.bottom_right)
          yield rect unless rect.empty?
        end
      end

      private def row_rect(y : Int32, depth : Int32, left : Float64, right : Float64) : Rect
        from = Corners.inset(left, depth + 0.5).ceil.to_i
        to = @width - Corners.inset(right, depth + 0.5).ceil.to_i
        Rect.new(from, y, to - from, 1)
      end
    end
  end
end
