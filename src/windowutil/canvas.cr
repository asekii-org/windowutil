module WindowUtil
  class Window
    # Draws into the CPU buffer of a window.
    #
    # Drawing methods take logical units; `#pixels` is in physical pixels.
    # A canvas is only valid inside the `Window#on_draw` block that received it.
    struct Canvas
      # Returns the premultiplied `0xAARRGGBB` pixels, row by row without padding.
      getter pixels : Slice(UInt32)

      getter pixel_width : Int32
      getter pixel_height : Int32

      # Returns the number of physical pixels per logical unit.
      getter scale : Float64

      # Returns the areas to repaint, in physical pixels. They never overlap.
      #
      # Drawing methods leave everything else untouched. Code that writes to
      # `#pixels` must do the same:
      #
      # ```
      # canvas.damage.each do |rect|
      #   rect.y.upto(rect.bottom - 1) do |row|
      #     canvas.pixels[row * canvas.pixel_width + rect.x, rect.width].fill(0xff202020_u32)
      #   end
      # end
      # ```
      getter damage : Slice(Rect)

      # Creates a canvas over *pixels*. Without *damage*, all of it is repainted.
      def initialize(@pixels : Slice(UInt32), @pixel_width : Int32, @pixel_height : Int32, @scale : Float64, damage : Slice(Rect)? = nil)
        @damage = damage || Slice.new(1, Rect.new(0, 0, @pixel_width, @pixel_height))
        unless @pixels.size == @pixel_width.to_i64 * @pixel_height
          raise ArgumentError.new("pixel count does not match the canvas size")
        end
      end

      # Returns the width in logical units.
      def width : Float64
        @pixel_width / @scale
      end

      # Returns the height in logical units.
      def height : Float64
        @pixel_height / @scale
      end

      # Replaces every pixel in `#damage` with *color*.
      def clear(color : Color) : Nil
        source = color.to_pixel
        each_line(Rect.new(0, 0, @pixel_width, @pixel_height), &.fill(source))
      end

      # Blends *color* over the part of a rectangle inside `#damage`.
      # Edges snap to whole pixels.
      def fill_rect(x : Number, y : Number, width : Number, height : Number, color : Color) : Nil
        left = snap(x, @pixel_width)
        right = snap(x + width, @pixel_width)
        top = snap(y, @pixel_height)
        bottom = snap(y + height, @pixel_height)
        return if left >= right || top >= bottom

        area = Rect.between(left, top, right, bottom)
        source = color.to_pixel
        if color.opaque?
          each_line(area, &.fill(source))
        else
          keep = 255_u32 - color.alpha
          each_line(area, &.map! { |pixel| source &+ Canvas.scale_pixel(pixel, keep) })
        end
      end

      # Clears everything outside a rounded rectangle that fills the canvas.
      # *radius* is in logical units.
      def clip_corners(radius : Number) : Nil
        clip_corners(Corners.all(radius))
      end

      # :ditto:
      def clip_corners(corners : Corners) : Nil
        clip_corner(corners.top_left, right: false, bottom: false)
        clip_corner(corners.top_right, right: true, bottom: false)
        clip_corner(corners.bottom_left, right: false, bottom: true)
        clip_corner(corners.bottom_right, right: true, bottom: true)
      end

      # :nodoc:
      # Multiplies all four channels by factor / 255, two channels at a time.
      def self.scale_pixel(pixel : UInt32, factor : UInt32) : UInt32
        low = (pixel & 0x00ff00ff_u32) &* factor &+ 0x00800080_u32
        low = ((low &+ ((low >> 8) & 0x00ff00ff_u32)) >> 8) & 0x00ff00ff_u32
        high = ((pixel >> 8) & 0x00ff00ff_u32) &* factor &+ 0x00800080_u32
        high = (high &+ ((high >> 8) & 0x00ff00ff_u32)) & 0xff00ff00_u32
        high | low
      end

      private def clip_corner(radius : Float64, right : Bool, bottom : Bool) : Nil
        reach = (radius * @scale).clamp(0.0, {@pixel_width, @pixel_height}.min / 2)
        size = reach.ceil.to_i
        # The middle row or column of an odd size belongs to one corner only.
        columns = {size, (right ? @pixel_width : @pixel_width + 1) // 2}.min
        rows = {size, (bottom ? @pixel_height : @pixel_height + 1) // 2}.min
        corner = Rect.new(right ? @pixel_width - columns : 0, bottom ? @pixel_height - rows : 0, columns, rows)
        @damage.each do |rect|
          area = rect.intersect(corner)
          next if area.empty?
          area.y.upto(area.bottom - 1) do |y|
            row = bottom ? @pixel_height - 1 - y : y
            area.x.upto(area.right - 1) do |x|
              column = right ? @pixel_width - 1 - x : x
              coverage = Corners.coverage(reach, column + 0.5, row + 0.5)
              next if coverage == 1.0
              index = y * @pixel_width + x
              @pixels[index] = Canvas.scale_pixel(@pixels[index], (coverage * 255).round.to_u32)
            end
          end
        end
      end

      private def each_line(area : Rect, & : Slice(UInt32) ->) : Nil
        @damage.each do |rect|
          part = rect.intersect(area)
          next if part.empty?
          part.y.upto(part.bottom - 1) do |row|
            yield @pixels[row * @pixel_width + part.x, part.width]
          end
        end
      end

      private def snap(value : Number, limit : Int32) : Int32
        (value * @scale).round.clamp(0, limit).to_i
      end
    end
  end
end
