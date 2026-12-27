module WindowUtil
  class Window
    # :nodoc:
    #
    # Touchpad gestures of one seat. Only the begin event names a surface, so the
    # window it hit receives the rest of the gesture.
    class GestureInput
      enum Kind
        Swipe
        Pinch
        Hold
      end

      HOLD_SINCE = 3

      @swipe : Wayland::Protocol::ZwpPointerGestureSwipeV1?
      @pinch : Wayland::Protocol::ZwpPointerGesturePinchV1?
      @hold : Wayland::Protocol::ZwpPointerGestureHoldV1?
      @kind = Kind::Swipe
      @window : Window?
      @time = 0_u32

      def initialize(@seat : Seat)
      end

      def attach(pointer : Wayland::Protocol::WlPointer, handle : Wayland::QueueHandle(App)) : Nil
        return unless manager = @seat.app.pointer_gestures
        @swipe = manager.get_swipe_gesture(pointer, handle) { |_, _, event, _, _, _| self.handle(event) }
        @pinch = manager.get_pinch_gesture(pointer, handle) { |_, _, event, _, _, _| self.handle(event) }
        return if manager.version < HOLD_SINCE
        @hold = manager.get_hold_gesture(pointer, handle) { |_, _, event, _, _, _| self.handle(event) }
      end

      def handle(event) : Nil
        return unless @swipe
        case event
        when Wayland::Protocol::ZwpPointerGestureSwipeV1::Event::Begin
          start(Kind::Swipe, event) { Window::Event::SwipeStarted.new(@seat, event.time, event.fingers) }
        when Wayland::Protocol::ZwpPointerGestureSwipeV1::Event::Update
          move(Kind::Swipe, event) { Window::Event::SwipeMoved.new(@seat, event.time, event.dx, event.dy) }
        when Wayland::Protocol::ZwpPointerGestureSwipeV1::Event::End
          finish(Kind::Swipe, event.time, event.cancelled != 0)
        when Wayland::Protocol::ZwpPointerGesturePinchV1::Event::Begin
          start(Kind::Pinch, event) { Window::Event::PinchStarted.new(@seat, event.time, event.fingers) }
        when Wayland::Protocol::ZwpPointerGesturePinchV1::Event::Update
          move(Kind::Pinch, event) do
            Window::Event::PinchMoved.new(@seat, event.time, event.dx, event.dy, event.scale, event.rotation)
          end
        when Wayland::Protocol::ZwpPointerGesturePinchV1::Event::End
          finish(Kind::Pinch, event.time, event.cancelled != 0)
        when Wayland::Protocol::ZwpPointerGestureHoldV1::Event::Begin
          start(Kind::Hold, event) { Window::Event::HoldStarted.new(@seat, event.time, event.fingers) }
        when Wayland::Protocol::ZwpPointerGestureHoldV1::Event::End
          finish(Kind::Hold, event.time, event.cancelled != 0)
        end
      end

      def forget(window : Window) : Nil
        @window = nil if @window.same?(window)
      end

      def destroy : Nil
        @swipe.try(&.destroy)
        @pinch.try(&.destroy)
        @hold.try(&.destroy)
        @swipe = @pinch = @hold = nil
        cancel
      end

      private def start(kind : Kind, event, & : -> Window::Event::Any) : Nil
        cancel
        window = event.surface.try { |surface| @seat.app.window_for(surface) }
        return unless window
        @kind = kind
        @window = window
        @time = event.time
        window.deliver(yield)
      end

      private def move(kind : Kind, event, & : -> Window::Event::Any) : Nil
        return unless (window = @window) && kind == @kind
        @time = event.time
        window.deliver(yield)
      end

      private def finish(kind : Kind, time : UInt32, cancelled : Bool) : Nil
        return unless (window = @window) && kind == @kind
        @window = nil
        window.deliver(
          case kind
          in .swipe? then Window::Event::SwipeEnded.new(@seat, time, cancelled)
          in .pinch? then Window::Event::PinchEnded.new(@seat, time, cancelled)
          in .hold?  then Window::Event::HoldEnded.new(@seat, time, cancelled)
          end
        )
      end

      private def cancel : Nil
        finish(@kind, @time, true)
      end
    end
  end
end
