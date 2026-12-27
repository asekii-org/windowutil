module WindowUtil
  class Window
    # Mouse cursor shapes for `Window#cursor=`.
    alias Cursor = Wayland::Protocol::WpCursorShapeDeviceV1::Shape

    # A mouse cursor drawn by the program, for `Window#cursor=`.
    #
    # The size and the hotspot, the point that clicks, are in logical pixels.
    # The block draws the picture and runs again for each scale it is shown at,
    # so one image can serve every window.
    #
    # ```
    # window.cursor = WindowUtil::Window::CursorImage.new(16, 16, hotspot_x: 8, hotspot_y: 8) do |canvas|
    #   canvas.fill_rect(7, 0, 2, 16, WindowUtil::Window::Color.new(0xffffffff))
    #   canvas.fill_rect(0, 7, 16, 2, WindowUtil::Window::Color.new(0xffffffff))
    # end
    # ```
    class CursorImage
      getter width : Int32
      getter height : Int32
      getter hotspot_x : Int32
      getter hotspot_y : Int32

      # Creates an image of *width* by *height*. Raises `ArgumentError` when it
      # is empty.
      def initialize(@width : Int32, @height : Int32, *, @hotspot_x : Int32 = 0, @hotspot_y : Int32 = 0, &@draw : Canvas ->)
        raise ArgumentError.new("cursor size must be positive") unless @width > 0 && @height > 0
      end

      # :nodoc:
      def draw(canvas : Canvas) : Nil
        @draw.call(canvas)
      end
    end

    # :nodoc:
    # A surface that is drawn once, for cursors and drag icons.
    class Picture
      getter surface : Wayland::Protocol::WlSurface
      @viewport : Wayland::Protocol::WpViewport? = nil

      def initialize(app : App, width : Int32, height : Int32, scale : Float64, & : Canvas ->)
        pixel_width = Math.max((width * scale).round.to_i, 1)
        pixel_height = Math.max((height * scale).round.to_i, 1)
        @buffer = ShmBuffer.new(app.shm, app.handle, pixel_width, pixel_height)
        @surface = app.compositor.create_surface(Wayland::NoopData.new)
        if viewporter = app.viewporter
          viewport = viewporter.get_viewport(@surface, Wayland::NoopData.new)
          viewport.set_destination(width, height)
          @viewport = viewport
        else
          @surface.set_buffer_scale(Math.max(scale.to_i, 1))
        end
        yield Canvas.new(@buffer.pixels, pixel_width, pixel_height, scale)
      end

      # Must follow the request that gives the surface its role.
      def show : Nil
        @surface.attach(@buffer.submit, 0, 0)
        @surface.damage_buffer(0, 0, @buffer.width, @buffer.height)
        @surface.commit
      end

      def destroy : Nil
        @viewport.try(&.destroy)
        @viewport = nil
        @surface.destroy
        @buffer.destroy
      end
    end

    # :nodoc:
    # Shows window cursors for one pointer or tablet tool.
    class CursorDevice
      # Shown when there is no cursor theme to take a shape from.
      ARROW = CursorImage.new(12, 18) do |canvas|
        {
          "X", "XX", "X.X", "X..X", "X...X", "X....X", "X.....X", "X......X", "X.......X",
          "X........X", "X.........X", "X......XXXXX", "X...X..X", "X..XX..X", "X.X  X..X",
          "XX   X..X", "X     X..X", "       XX",
        }.each_with_index do |row, y|
          row.each_char_with_index do |char, x|
            next if char == ' '
            canvas.fill_rect(x, y, 1, 1, Color.new(char == 'X' ? 0x000000ff_u32 : 0xffffffff_u32))
          end
        end
      end

      # When the next frame of an animated cursor is due.
      getter deadline : Time::Instant? = nil

      @picture : Picture? = nil
      # What the picture was drawn from.
      @drawn : {CursorImage, Float64}? = nil
      # Shows shapes from the cursor theme where the compositor can't.
      @themed : Wayland::Protocol::WlSurface? = nil
      @frames = [] of ThemedCursor
      @frame = 0

      def initialize(@app : App, @shapes : Wayland::Protocol::WpCursorShapeDeviceV1?)
      end

      # *serial* is that of the event with which *proxy* entered *window*.
      def apply(proxy : Wayland::Protocol::WlPointer | Wayland::Protocol::ZwpTabletToolV2, serial : UInt32, window : Window) : Nil
        case cursor = window.cursor
        in CursorImage
          show_image(proxy, serial, cursor, window.scale)
          drop_themed
        in Cursor
          if shapes = @shapes
            cursor = Cursor::Default if shapes.version < 2 && cursor > Cursor::ZoomOut
            shapes.set_shape(serial, cursor)
            drop_picture
          elsif (frames = @app.cursor_themes.find(cursor, window.scale)).empty?
            show_image(proxy, serial, ARROW, window.scale)
            drop_themed
          else
            show_themed(proxy, serial, frames)
            drop_picture
          end
        in Nil
          proxy.set_cursor(serial, nil, 0, 0)
          drop_picture
          drop_themed
        end
      end

      # Shows the next frame if it is due, and returns whether it was.
      def advance(now : Time::Instant) : Bool
        return false unless (deadline = @deadline) && now >= deadline
        return false unless surface = @themed
        @frame = (@frame + 1) % @frames.size
        draw_frame(surface, now)
        true
      end

      # Stops the animation, once the pointer or tool has left the window.
      def stop : Nil
        @deadline = nil
      end

      def destroy : Nil
        drop_picture
        drop_themed
        @shapes.try(&.destroy)
        @shapes = nil
      end

      # Attaches the picture each time, because the compositor unmaps a cursor
      # surface once it stops being the cursor.
      private def show_image(proxy, serial : UInt32, image : CursorImage, scale : Float64) : Nil
        previous = @picture
        if previous && @drawn == {image, scale}
          picture = previous
        else
          picture = Picture.new(@app, image.width, image.height, scale) { |canvas| image.draw(canvas) }
          @picture = picture
          @drawn = {image, scale}
        end
        proxy.set_cursor(serial, picture.surface, image.hotspot_x, image.hotspot_y)
        picture.show
        previous.destroy if previous && !previous.same?(picture)
      end

      private def show_themed(proxy, serial : UInt32, frames : Array(ThemedCursor)) : Nil
        surface = @themed ||= @app.compositor.create_surface(Wayland::NoopData.new)
        @frames = frames
        @frame = 0
        proxy.set_cursor(serial, surface, frames[0].hotspot_x, frames[0].hotspot_y)
        draw_frame(surface, App.now)
      end

      private def draw_frame(surface : Wayland::Protocol::WlSurface, now : Time::Instant) : Nil
        frame = @frames[@frame]
        surface.set_buffer_scale(frame.scale)
        surface.attach(frame.buffer, 0, 0)
        surface.damage_buffer(0, 0, frame.width, frame.height)
        surface.commit
        @deadline = @frames.size > 1 && frame.delay > Time::Span.zero ? now + frame.delay : nil
      end

      private def drop_themed : Nil
        @deadline = nil
        @themed.try(&.destroy)
        @themed = nil
      end

      private def drop_picture : Nil
        @picture.try(&.destroy)
        @picture = nil
        @drawn = nil
      end
    end
  end
end
