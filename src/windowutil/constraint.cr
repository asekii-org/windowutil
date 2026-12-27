module WindowUtil
  class Window
    # :nodoc:
    #
    # One window's hold on one seat's pointer. The compositor turns it on and off
    # as the pointer focus changes, for as long as the object lives.
    class PointerConstraint
      # Two fields, because a union of both classes widens to `Proxy`.
      @lock : Wayland::Protocol::ZwpLockedPointerV1?
      @confinement : Wayland::Protocol::ZwpConfinedPointerV1?
      @active = false

      def initialize(@seat : Seat, @window : Window, @mode : PointerMode)
      end

      def attach(pointer : Wayland::Protocol::WlPointer, handle : Wayland::QueueHandle(App)) : Nil
        return unless manager = @seat.app.pointer_constraints
        lifetime = Wayland::Protocol::ZwpPointerConstraintsV1::Lifetime::Persistent
        surface = @window.surface
        case @mode
        in .free?
        in .locked?
          @lock = manager.lock_pointer(surface, pointer, nil, lifetime, handle) { |_, _, event, _, _, _| self.handle(event) }
        in .confined?
          @confinement = manager.confine_pointer(surface, pointer, nil, lifetime, handle) { |_, _, event, _, _, _| self.handle(event) }
        end
      end

      def handle(event) : Nil
        return unless @lock || @confinement
        case event
        when Wayland::Protocol::ZwpLockedPointerV1::Event::Locked, Wayland::Protocol::ZwpConfinedPointerV1::Event::Confined
          activate(true)
        when Wayland::Protocol::ZwpLockedPointerV1::Event::Unlocked, Wayland::Protocol::ZwpConfinedPointerV1::Event::Unconfined
          activate(false)
        end
      end

      # Returns false unless this is a lock.
      def hint(x : Float64, y : Float64) : Bool
        return false unless lock = @lock
        lock.set_cursor_position_hint(x, y)
        true
      end

      def destroy : Nil
        lock, @lock = @lock, nil
        confinement, @confinement = @confinement, nil
        lock.try(&.destroy)
        confinement.try(&.destroy)
        activate(false)
      end

      private def activate(active : Bool) : Nil
        return if active == @active
        @active = active
        @window.deliver(Window::Event::PointerModeChanged.new(@seat, active ? @mode : PointerMode::Free))
      end
    end
  end
end
