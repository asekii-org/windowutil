module WindowUtil
  class Window
    # A monitor or other screen the compositor shows windows on.
    class Output
      # Returns the connector name, such as `"DP-1"`, or `nil` if the compositor
      # does not send one.
      getter name : String?
      getter description : String?
      # Returns the width of the current mode in physical pixels.
      getter width = 0
      # Returns the height of the current mode in physical pixels.
      getter height = 0
      # Returns the left edge in the compositor's screen layout.
      getter x = 0
      # Returns the top edge in the compositor's screen layout.
      getter y = 0
      # Returns the refresh rate in Hz, or 0 when the compositor doesn't know it.
      getter refresh_rate = 0.0
      # Returns the manufacturer, as the compositor words it.
      getter make : String?
      # Returns the model, as the compositor words it.
      getter model : String?
      # Returns the integer scale; `Window#scale` is exact.
      getter scale = 1
      # :nodoc:
      getter global : UInt32
      # :nodoc:
      getter proxy : Wayland::Protocol::WlOutput?

      @logical : Wayland::Protocol::ZxdgOutputV1? = nil
      @logical_size : {Int32, Int32}? = nil
      # Whether the position came from the xdg output, which wins over the
      # geometry of the wl_output.
      @logical_position = false

      # :nodoc:
      def initialize(@global : UInt32)
      end

      # Returns whether the output is still there.
      def connected? : Bool
        !@proxy.nil?
      end

      def inspect(io : IO) : Nil
        io << "#<WindowUtil::Window::Output " << (@name || @global) << '>'
      end

      def to_s(io : IO) : Nil
        inspect(io)
      end

      # Returns the size in logical pixels, the unit of window sizes and of `#x`
      # and `#y`.
      def logical_size : {Int32, Int32}
        @logical_size || {width // scale, height // scale}
      end

      # :nodoc:
      def track(manager : Wayland::Protocol::ZxdgOutputManagerV1, handle : Wayland::QueueHandle(App)) : Nil
        return unless proxy = @proxy
        @logical = manager.get_xdg_output(proxy, handle) do |_, _, event, _, _, _|
          case event
          when Wayland::Protocol::ZxdgOutputV1::Event::LogicalPosition
            @logical_position = true
            @x, @y = event.x, event.y
          when Wayland::Protocol::ZxdgOutputV1::Event::LogicalSize
            @logical_size = {event.width, event.height}
          end
        end
      end

      # :nodoc:
      def bind(registry : Wayland::Protocol::WlRegistry, version : UInt32, handle : Wayland::QueueHandle(App)) : Nil
        @proxy = registry.bind(Wayland::Protocol::WlOutput, @global, version, handle) do |_, _, event, _, _, _|
          case event
          when Wayland::Protocol::WlOutput::Event::Mode
            # Only the current mode counts; bit 0 marks it.
            if event.flags.raw.bits_set?(1_u32)
              @width, @height = event.width, event.height
              @refresh_rate = event.refresh / 1000
            end
          when Wayland::Protocol::WlOutput::Event::Geometry
            @x, @y = event.x, event.y unless @logical_position
            @make, @model = event.make, event.model
          when Wayland::Protocol::WlOutput::Event::Scale       then @scale = event.factor
          when Wayland::Protocol::WlOutput::Event::Name        then @name = event.name
          when Wayland::Protocol::WlOutput::Event::Description then @description = event.description
          end
        end
      end

      # :nodoc:
      def destroy : Nil
        @logical.try(&.destroy)
        @logical = nil
        if proxy = @proxy
          @proxy = nil
          proxy.release if proxy.version >= Wayland::Protocol::WlOutput::REQ_RELEASE_SINCE
        end
      end
    end
  end
end
