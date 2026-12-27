module WindowUtil
  class Window
    # An icon for `Window#icon=`: the name of a themed icon, a drawing, or both.
    #
    # ```
    # window.icon = WindowUtil::Window::Icon.new("accessories-text-editor")
    # window.icon = WindowUtil::Window::Icon.new(64) do |canvas|
    #   canvas.fill_rect(8, 8, 48, 48, WindowUtil::Window::Color.new(0x3daee9ff))
    # end
    # ```
    class Icon
      # Returns the name of the themed icon.
      getter name : String?
      # Returns the edge length of the drawing in logical units, 0 without one.
      getter size : Int32 = 0

      @draw : (Canvas ->)?

      # Creates an icon from the icon theme.
      def initialize(name : String)
        @name = name
      end

      # Creates a square icon with edges of *size* logical units.
      #
      # The block runs once for every pixel size the compositor wants, on a
      # transparent canvas that always measures *size* units. With a *name*, the
      # drawing is for compositors whose theme lacks that icon.
      def initialize(@size : Int32, @name : String? = nil, &draw : Canvas ->)
        raise ArgumentError.new("icon size must be positive") unless @size > 0
        @draw = draw
      end

      # :nodoc:
      def drawn? : Bool
        !@draw.nil?
      end

      # :nodoc:
      def draw(pixels : Slice(UInt32), edge : Int32) : Nil
        @draw.try(&.call(Canvas.new(pixels, edge, edge, edge / @size)))
      end
    end

    # :nodoc:
    # Hands icons to the compositor in the sizes it prefers.
    class IconManager
      DEFAULT_SIZES = [16, 32, 48, 64, 128]
      SCALES        = {1, 2}

      @sizes = DEFAULT_SIZES
      @announced = [] of Int32

      def initialize(@app : App, @manager : Wayland::Protocol::XdgToplevelIconManagerV1)
      end

      def handle(event) : Nil
        case event
        when Wayland::Protocol::XdgToplevelIconManagerV1::Event::IconSize
          @announced << event.size if event.size > 0
        when Wayland::Protocol::XdgToplevelIconManagerV1::Event::Done
          sizes = @announced.empty? ? DEFAULT_SIZES : @announced.uniq
          @announced = [] of Int32
          return if sizes == @sizes
          @sizes = sizes
          @app.each_window do |window|
            icon = window.icon
            window.apply_icon(icon) if icon && icon.drawn?
          end
        end
      end

      # Stages *icon*, or the default one for nil, for the next commit.
      def assign(toplevel : Wayland::Protocol::XdgToplevel, icon : Icon?) : Nil
        return @manager.set_icon(toplevel, nil) unless icon
        buffers = [] of ShmBuffer
        object = @manager.create_icon(Wayland::NoopData.new)
        begin
          icon.name.try { |name| object.set_name(name) }
          add_buffers(object, icon, buffers) if icon.drawn?
          @manager.set_icon(toplevel, object)
        ensure
          # The protocol forbids destroying a buffer before its icon.
          object.destroy
          buffers.each(&.destroy)
        end
      end

      private def add_buffers(object : Wayland::Protocol::XdgToplevelIconV1, icon : Icon, buffers : Array(ShmBuffer)) : Nil
        @sizes.each do |size|
          SCALES.each do |scale|
            edge = size * scale
            buffer = ShmBuffer.new(@app.shm, @app.handle, edge, edge)
            buffers << buffer
            icon.draw(buffer.pixels, edge)
            object.add_buffer(buffer.submit, scale)
          end
        end
      end
    end
  end
end
