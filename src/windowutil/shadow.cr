module WindowUtil
  class Window
    # Drop shadow around a window.
    struct Shadow
      # Returns how far the shadow fades out beyond the window, in logical units.
      getter size : Int32
      getter color : Color
      # Returns the horizontal and vertical displacement in logical units.
      getter offset : {Int32, Int32}

      # Creates a shadow. Raises `ArgumentError` unless *size* is positive.
      def initialize(@size : Int32 = 24, color : Color | Int = Color.new(0x00000066), @offset : {Int32, Int32} = {0, 6})
        raise ArgumentError.new("shadow size must be positive") if @size < 1
        @color = color.is_a?(Color) ? color : Color.new(color)
      end
    end

    # :nodoc:
    # Splits the area around a shape into four corners and four edges. Along an
    # edge the shadow does not change, so one short texture stretches over its
    # whole length. All tile borders lie on pixel boundaries; at fractional scales
    # neighboring tiles would otherwise overlap or leave gaps.
    struct ShadowLayout
      TILES = 8

      # Tile borders along one axis: the outer ends, the two joints between
      # corners and edge, and the far side of the content.
      private record Axis, from : Int32, first : Int32, second : Int32, far : Int32, to : Int32, needed : Int32

      getter shape : Shape

      @columns : Axis
      @rows : Axis

      def initialize(@shadow : Shadow, @shape : Shape, @scale : PixelScale)
        dx, dy = @shadow.offset
        corners, free = @shape.corners, @shape.free
        left = extents(free.left?, -dx, {corners.top_left, corners.bottom_left}.max)
        right = extents(free.right?, dx, {corners.top_right, corners.bottom_right}.max)
        top = extents(free.top?, -dy, {corners.top_left, corners.top_right}.max)
        bottom = extents(free.bottom?, dy, {corners.bottom_left, corners.bottom_right}.max)
        @columns = axis(left, right, @shape.width)
        @rows = axis(top, bottom, @shape.height)
      end

      # Returns the smallest layout whose textures are the same as here.
      def model : ShadowLayout
        width = {@shape.width, @columns.needed}.min
        height = {@shape.height, @rows.needed}.min
        ShadowLayout.new(@shadow, @shape.resized(width, height), @scale)
      end

      def tiles : StaticArray(Rect, TILES)
        x, y = @columns, @rows
        StaticArray[
          Rect.between(x.from, y.from, x.first, y.first),
          Rect.between(x.first, y.from, x.second, 0),
          Rect.between(x.second, y.from, x.to, y.first),
          Rect.between(x.from, y.first, 0, y.second),
          Rect.between(x.far, y.first, x.to, y.second),
          Rect.between(x.from, y.second, x.first, y.to),
          Rect.between(x.first, y.far, x.second, y.to),
          Rect.between(x.second, y.second, x.to, y.to),
        ]
      end

      # Outer reach of the shadow on one side, and the distance from the corner at
      # which it stops changing along the neighboring edges.
      private def extents(free : Bool, shift : Int32, radius : Float64) : {Int32, Int32}
        return {0, 0} unless free
        rounded = radius.ceil.to_i
        { {@shadow.size + shift, 0}.max, {rounded + @shadow.size - shift, rounded}.max }
      end

      private def axis(near : {Int32, Int32}, far : {Int32, Int32}, length : Int32) : Axis
        reach_near, inner_near = near
        reach_far, inner_far = far
        grid = @scale.grid
        first = @scale.ceil(inner_near)
        second = @scale.floor(length - inner_far)
        # One grid step of edge, with the far side at the same offset to the grid.
        needed = first + grid + inner_far + (length - inner_far) % grid
        if second < first
          # Too small for an edge: the corner tiles meet.
          first = second = @scale.floor((length.to_i64 * inner_near // (inner_near + inner_far)).to_i)
        end
        Axis.new(@scale.floor(-reach_near), first, second, @scale.floor(length), @scale.ceil(length + reach_far), needed)
      end
    end

    # :nodoc:
    # Computes shadow pixels. The rounded shape is cut into horizontal slabs; a
    # blurred slab is the product of a column and a row profile.
    struct ShadowPainter
      private record Slab, left : Float64, right : Float64, top : Float64, bottom : Float64

      # Weights below this never change an 8-bit pixel.
      private NEGLIGIBLE = 1e-4

      @spread : Float64
      @slabs : Array(Slab)

      def initialize(@shadow : Shadow, @shape : Shape, @scale : PixelScale)
        # The size spans three standard deviations.
        @spread = @shadow.size / 3 * Math.sqrt(2.0)
        @slabs = build_slabs
      end

      # Fills *pixels*, a texture of *width* by *height* pixels, with the shadow
      # below *rect*.
      def paint(pixels : Slice(UInt32), width : Int32, height : Int32, rect : Rect) : Nil
        factor = @scale.factor
        # The tile starts on a pixel boundary.
        left = (rect.x * factor).round
        top = (rect.y * factor).round
        columns = @slabs.map do |slab|
          Array.new(width) { |column| mass(slab.left, slab.right, (left + column + 0.5) / factor) }
        end
        color = @shadow.color.to_pixel
        sums = Array.new(width, 0.0)
        height.times do |row|
          y = top + row + 0.5
          sums.fill(0.0)
          @slabs.each_with_index do |slab, index|
            weight = mass(slab.top, slab.bottom, y / factor)
            next if weight < NEGLIGIBLE
            profile = columns.unsafe_fetch(index)
            width.times { |column| sums.unsafe_put(column, sums.unsafe_fetch(column) + weight * profile.unsafe_fetch(column)) }
          end
          width.times do |column|
            x = left + column + 0.5
            # Nothing may show through the translucent window.
            outside = beyond?(x, y) ? 0.0 : 1.0 - @shape.coverage(x, y, @scale)
            alpha = (sums[column] * outside * 255).round.clamp(0.0, 255.0).to_u32
            pixels[row * width + column] = Canvas.scale_pixel(color, alpha)
          end
        end
      end

      # Whether a pixel lies past a side that borders on something. Tiles reach
      # there when the content does not end on a pixel boundary.
      private def beyond?(x : Float64, y : Float64) : Bool
        free = @shape.free
        (x < 0 && !free.left?) || (y < 0 && !free.top?) ||
          (x > @scale.pixels(@shape.width) && !free.right?) ||
          (y > @scale.pixels(@shape.height) && !free.bottom?)
      end

      private def build_slabs : Array(Slab)
        dx, dy = @shadow.offset
        corners, free = @shape.corners, @shape.free
        # Past a bordering side the shadow continues as if the window did.
        far = @shadow.size * 4
        left = (free.left? ? 0 : -far) + dx.to_f64
        right = @shape.width + (free.right? ? 0 : far) + dx.to_f64
        top = (free.top? ? 0 : -far) + dy.to_f64
        bottom = @shape.height + (free.bottom? ? 0 : far) + dy.to_f64
        upper = {corners.top_left, corners.top_right}.max
        lower = {corners.bottom_left, corners.bottom_right}.max

        slabs = [Slab.new(left, right, top + upper, bottom - lower)]
        each_step(upper) do |from, to|
          depth = (from + to) / 2
          slabs << Slab.new(left + Corners.inset(corners.top_left, depth), right - Corners.inset(corners.top_right, depth), top + from, top + to)
        end
        each_step(lower) do |from, to|
          depth = (from + to) / 2
          slabs << Slab.new(left + Corners.inset(corners.bottom_left, depth), right - Corners.inset(corners.bottom_right, depth), bottom - to, bottom - from)
        end
        slabs
      end

      private def each_step(radius : Float64, & : Float64, Float64 ->) : Nil
        count = radius.ceil.to_i
        count.times { |index| yield radius * index / count, radius * (index + 1) / count }
      end

      # Share of a Gaussian centred at *point* that falls between two positions.
      private def mass(from : Float64, to : Float64, point : Float64) : Float64
        (Math.erf((to - point) / @spread) - Math.erf((from - point) / @spread)) / 2
      end
    end

    # :nodoc:
    # One synchronized subsurface below the window. Its state applies with the
    # next commit of the window.
    class ShadowTile
      @surface : Wayland::Protocol::WlSurface
      @subsurface : Wayland::Protocol::WlSubsurface
      @viewport : Wayland::Protocol::WpViewport
      @buffer : ShmBuffer?
      @rect : Rect?

      def initialize(app : App, subcompositor : Wayland::Protocol::WlSubcompositor, viewporter : Wayland::Protocol::WpViewporter, parent : Wayland::Protocol::WlSurface)
        @surface = app.compositor.create_surface(Wayland::NoopData.new)
        @subsurface = subcompositor.get_subsurface(@surface, parent, Wayland::NoopData.new)
        @subsurface.place_below(parent)
        @viewport = viewporter.get_viewport(@surface, Wayland::NoopData.new)
        # An empty region lets input pass; no region would catch all of it.
        region = app.compositor.create_region(Wayland::NoopData.new)
        @surface.set_input_region(region)
        region.destroy
      end

      # Shows *buffer* stretched over *rect*. The caller keeps owning the buffer.
      def show(buffer : ShmBuffer, rect : Rect) : Nil
        attached = @buffer.same?(buffer)
        return if attached && @rect == rect
        @subsurface.set_position(rect.x, rect.y)
        @viewport.set_destination(rect.width, rect.height)
        unless attached
          @surface.attach(buffer.submit, 0, 0)
          @surface.damage_buffer(0, 0, Int32::MAX, Int32::MAX)
        end
        @surface.commit
        @buffer = buffer
        @rect = rect
      end

      # Unmaps the tile.
      def hide : Nil
        return unless @buffer
        @surface.attach(nil, 0, 0)
        @surface.commit
        @buffer = nil
        @rect = nil
      end

      def destroy : Nil
        @viewport.destroy
        @subsurface.destroy
        @surface.destroy
      end
    end

    # :nodoc:
    # Keeps the shadow tiles of one window in step with its shape.
    class ShadowSurfaces
      @tiles : Array(ShadowTile)
      @textures : Array(ShmBuffer?)
      @placed : {Shadow, Shape, PixelScale}?
      @painted : {Shadow, Shape, PixelScale}?

      def initialize(@app : App, subcompositor : Wayland::Protocol::WlSubcompositor, viewporter : Wayland::Protocol::WpViewporter, parent : Wayland::Protocol::WlSurface)
        @tiles = Array.new(ShadowLayout::TILES) { ShadowTile.new(@app, subcompositor, viewporter, parent) }
        @textures = Array(ShmBuffer?).new(ShadowLayout::TILES, nil)
        @retired = [] of ShmBuffer
      end

      # Stages *shadow* around *shape* for the next commit of the window.
      def update(shadow : Shadow?, shape : Shape, scale : PixelScale) : Nil
        sweep
        return hide if shadow.nil? || shape.free.none?
        placed = {shadow, shape, scale}
        return if @placed == placed
        @placed = placed

        layout = ShadowLayout.new(shadow, shape, scale)
        paint(shadow, layout.model, scale)
        layout.tiles.each_with_index do |rect, index|
          if (texture = @textures[index]) && !rect.empty?
            @tiles[index].show(texture, rect)
          else
            @tiles[index].hide
          end
        end
      end

      def destroy : Nil
        @tiles.each(&.destroy)
        @textures.each(&.try(&.destroy))
        @textures.fill(nil)
        @retired.each(&.destroy)
        @retired.clear
      end

      private def paint(shadow : Shadow, model : ShadowLayout, scale : PixelScale) : Nil
        painted = {shadow, model.shape, scale}
        return if @painted == painted
        @painted = painted
        painter = ShadowPainter.new(shadow, model.shape, scale)
        model.tiles.each_with_index do |rect, index|
          replace(index, rect.empty? ? nil : texture(painter, rect, scale))
        end
      end

      private def texture(painter : ShadowPainter, rect : Rect, scale : PixelScale) : ShmBuffer
        width, height = scale.pixels(rect.width), scale.pixels(rect.height)
        buffer = ShmBuffer.new(@app.shm, @app.handle, width, height)
        painter.paint(buffer.pixels, width, height, rect)
        buffer
      end

      private def hide : Nil
        return unless @placed
        @placed = @painted = nil
        @tiles.each(&.hide)
        @textures.each_index { |index| replace(index, nil) }
      end

      private def replace(index : Int32, texture : ShmBuffer?) : Nil
        @textures[index].try { |previous| @retired << previous }
        @textures[index] = texture
      end

      # A buffer must outlive the compositor's use of it.
      private def sweep : Nil
        @retired.reject! do |buffer|
          next false if buffer.busy?
          buffer.destroy
          true
        end
      end
    end
  end
end
