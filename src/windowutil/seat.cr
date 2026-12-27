module WindowUtil
  class Window
    # Edge or corner dragged by `Window#begin_resize`.
    alias ResizeEdge = Wayland::Protocol::XdgToplevel::ResizeEdge

    # One user's set of input devices: a pointer, a keyboard, a touchscreen, tablets
    # and an input method.
    class Seat
      # Returns the name the compositor gave the seat, such as `"seat0"`.
      getter name : String? = nil

      # :nodoc:
      getter app : App
      # :nodoc:
      getter global : UInt32

      @proxy : Wayland::Protocol::WlSeat? = nil
      @pointer : PointerInput? = nil
      @keyboard : KeyboardInput? = nil
      @touch : TouchInput? = nil
      @tablet : TabletInput? = nil
      @input_method : InputMethod? = nil
      @clipboard : DataClipboard? = nil
      @primary_selection : PrimaryClipboard? = nil

      # :nodoc:
      # Serial of the latest press, even if its window has closed since.
      getter last_serial : UInt32? = nil

      # :nodoc:
      property selection_serial : UInt32? = nil

      # :nodoc:
      # Position of that press among the presses of all seats.
      getter last_order : UInt64 = 0_u64

      # Returns what the user copied last.
      def clipboard : Clipboard
        data_clipboard
      end

      # Returns what the user selected last, for pasting with a middle click.
      def primary_selection : Clipboard
        primary_clipboard
      end

      # :nodoc:
      def start_drag(window : Window, payload : Payload, actions : DragActions, serial : UInt32, icon : Picture?) : Bool
        data_clipboard.start_drag(window, payload, actions, serial, icon)
      end

      # :nodoc:
      def record_press(window : Window, serial : UInt32) : Press
        @last_serial = serial
        @selection_serial = serial
        @last_order = @app.next_press
        Press.new(window, serial, @last_order)
      end

      private def data_clipboard : DataClipboard
        @clipboard ||= DataClipboard.new(self)
      end

      private def primary_clipboard : PrimaryClipboard
        @primary_selection ||= PrimaryClipboard.new(self)
      end

      # :nodoc:
      def initialize(@app : App, @global : UInt32)
      end

      # Returns the modifiers in effect on the seat's keyboard.
      def modifiers : Modifiers
        @keyboard.try(&.modifiers) || Modifiers::None
      end

      def inspect(io : IO) : Nil
        io << "#<WindowUtil::Window::Seat " << (@name || @global) << '>'
      end

      def to_s(io : IO) : Nil
        inspect(io)
      end

      # :nodoc:
      def proxy : Wayland::Protocol::WlSeat
        @proxy || raise Wayland::WaylandError.new("seat is not bound")
      end

      # :nodoc:
      def bind(registry : Wayland::Protocol::WlRegistry, version : UInt32, handle : Wayland::QueueHandle(App)) : Nil
        @proxy = registry.bind(Wayland::Protocol::WlSeat, @global, version, handle) do |_, _, event, _, _, _|
          case event
          when Wayland::Protocol::WlSeat::Event::Capabilities then update_devices(event.capabilities.raw, handle)
          when Wayland::Protocol::WlSeat::Event::Name         then @name = event.name
          end
        end
        if (manager = @app.tablets) && (proxy = @proxy)
          tablet = TabletInput.new(self)
          @tablet = tablet
          tablet.attach(manager, proxy, handle)
        end
        if (manager = @app.text_inputs) && (proxy = @proxy)
          input_method = InputMethod.new(self)
          @input_method = input_method
          input_method.attach(manager, proxy, handle)
        end
        if (manager = @app.data_devices) && (proxy = @proxy)
          data_clipboard.attach(manager, proxy, handle)
        end
        if (manager = @app.primary_selections) && (proxy = @proxy)
          primary_clipboard.attach(manager, proxy, handle)
        end
      end

      # :nodoc:
      # Returns the latest press of any kind on any window.
      def last_press : Press?
        presses = pointing_presses
        @keyboard.try(&.last_press).try { |press| presses << press }
        presses.max_by?(&.order)
      end

      # :nodoc:
      #
      # Returns the latest press on *window*, only while still held if *held*.
      def press_on(window : Window, held : Bool) : Press?
        pointing_presses
          .select { |press| press.window.same?(window) && (press.held? || !held) }
          .max_by?(&.order)
      end

      # :nodoc:
      def refresh_cursor(window : Window) : Nil
        @pointer.try(&.refresh_cursor(window))
        @tablet.try(&.refresh_cursor(window))
      end

      # :nodoc:
      def update_text_input(window : Window) : Nil
        @input_method.try(&.update(window))
      end

      # :nodoc:
      def stop_repeat : Nil
        @keyboard.try(&.stop_repeat)
      end

      # :nodoc:
      def constrain(window : Window) : Nil
        @pointer.try(&.constrain(window))
      end

      # :nodoc:
      def hint_pointer(window : Window, x : Float64, y : Float64) : Bool
        @pointer.try(&.hint(window, x, y)) || false
      end

      # :nodoc:
      # When the next key repeat or cursor frame is due.
      def deadline : Time::Instant?
        {@keyboard.try(&.repeat_deadline), @pointer.try(&.cursor_deadline), @tablet.try(&.cursor_deadline)}
          .to_a.compact.min?
      end

      # :nodoc:
      # Repeats the key and shows the cursor frames that are due, and returns
      # whether there were any.
      def run_due(now : Time::Instant) : Bool
        moved = @pointer.try(&.advance_cursor(now)) || false
        moved = true if @tablet.try(&.advance_cursor(now))
        moved = true if @keyboard.try(&.repeat_due(now))
        moved
      end

      # :nodoc:
      def forget(window : Window) : Nil
        @pointer.try(&.forget(window))
        @keyboard.try(&.forget(window))
        @touch.try(&.forget(window))
        @tablet.try(&.forget(window))
        @input_method.try(&.forget(window))
        @clipboard.try(&.forget(window))
      end

      # :nodoc:
      def destroy : Nil
        drop_pointer
        drop_keyboard
        drop_touch
        @tablet.try(&.destroy)
        @tablet = nil
        @input_method.try(&.destroy)
        @input_method = nil
        @clipboard.try(&.destroy)
        @primary_selection.try(&.destroy)
        if proxy = @proxy
          @proxy = nil
          proxy.release if proxy.version >= 5
        end
      end

      private def pointing_presses : Array(Press)
        presses = [] of Press
        @pointer.try(&.press).try { |press| presses << press }
        @touch.try(&.press).try { |press| presses << press }
        @tablet.try(&.each_press { |press| presses << press })
        presses
      end

      private def update_devices(capabilities : UInt32, handle : Wayland::QueueHandle(App)) : Nil
        if capabilities.bits_set?(1_u32)
          @pointer ||= add_pointer(handle)
        else
          drop_pointer
        end
        if capabilities.bits_set?(2_u32)
          @keyboard ||= add_keyboard(handle)
        else
          drop_keyboard
        end
        if capabilities.bits_set?(4_u32)
          @touch ||= add_touch(handle)
        else
          drop_touch
        end
      end

      private def add_pointer(handle : Wayland::QueueHandle(App)) : PointerInput
        input = PointerInput.new(self)
        input.attach(proxy.get_pointer(handle) { |_, _, event, _, _, _| input.handle(event) }, handle)
        @app.windows.each { |window| input.constrain(window) }
        input
      end

      private def add_keyboard(handle : Wayland::QueueHandle(App)) : KeyboardInput
        input = KeyboardInput.new(self)
        input.attach(proxy.get_keyboard(handle) { |_, _, event, _, _, _| input.handle(event) })
        input
      end

      private def add_touch(handle : Wayland::QueueHandle(App)) : TouchInput
        input = TouchInput.new(self)
        input.attach(proxy.get_touch(handle) { |_, _, event, _, _, _| input.handle(event) })
        input
      end

      private def drop_pointer : Nil
        input, @pointer = @pointer, nil
        input.try(&.destroy)
      end

      private def drop_keyboard : Nil
        input, @keyboard = @keyboard, nil
        input.try(&.destroy)
      end

      private def drop_touch : Nil
        input, @touch = @touch, nil
        input.try(&.destroy)
      end
    end

    # :nodoc:
    #
    # A button or touch press whose serial can start a move, resize or menu.
    class Press
      getter window : Window
      getter serial : UInt32
      getter order : UInt64
      property? held : Bool = true

      def initialize(@window, @serial, @order)
      end
    end

    # :nodoc:
    #
    # Events held back until the compositor's `frame`, each with its own target,
    # since one frame may leave one window and enter another.
    class InputBatch
      @entries = [] of {Window, Window::Event::Any}

      def add(window : Window, event : Window::Event::Any) : Nil
        @entries << {window, event}
      end

      # Hands over all events. Handlers may close windows; those get nothing more.
      def deliver : Nil
        return if @entries.empty?
        entries, @entries = @entries, [] of {Window, Window::Event::Any}
        entries.each { |window, event| window.deliver(event) }
      end
    end

    # :nodoc:
    class PointerInput
      # Scroll events of one frame, merged. Index 0 is vertical, 1 horizontal, as in
      # `wl_pointer.axis`.
      private struct Scroll
        property time : UInt32 = 0_u32
        property source : ScrollSource = ScrollSource::Unknown
        property? stopped : Bool = false
        property? inverted : Bool = false
        property? pending : Bool = false
        getter distance = StaticArray(Float64, 2).new(0.0)
        getter discrete = StaticArray(Float64, 2).new(0.0)
        getter high_resolution = StaticArray(Float64, 2).new(0.0)

        def move(axis : UInt32, value : Float64) : Nil
          @distance[axis] += value if axis < 2
          @pending = true
        end

        def step(axis : UInt32, value : Float64) : Nil
          @discrete[axis] += value if axis < 2
          @pending = true
        end

        def step120(axis : UInt32, value : Float64) : Nil
          @high_resolution[axis] += value / 120 if axis < 2
          @pending = true
        end

        def steps(axis : Int32) : Float64
          high_resolution[axis] == 0 ? discrete[axis] : high_resolution[axis]
        end
      end

      getter press : Press? = nil

      @proxy : Wayland::Protocol::WlPointer? = nil
      @cursor : CursorDevice? = nil
      @window : Window? = nil
      @enter_serial = 0_u32
      @x = 0.0
      @y = 0.0
      @buttons = Set(UInt32).new
      @clicks = ClickCounter.new
      @scroll = Scroll.new
      @batch = InputBatch.new

      @handle : Wayland::QueueHandle(App)?
      @relative : Wayland::Protocol::ZwpRelativePointerV1?
      @gestures : GestureInput
      @constraints = {} of Window => PointerConstraint

      def initialize(@seat : Seat)
        @gestures = GestureInput.new(@seat)
      end

      def attach(proxy : Wayland::Protocol::WlPointer, handle : Wayland::QueueHandle(App)) : Nil
        @proxy = proxy
        @handle = handle
        app = @seat.app
        @cursor = CursorDevice.new(app, app.cursor_shapes.try(&.get_pointer(proxy, Wayland::NoopData.new)))
        @relative = app.relative_pointers.try(&.get_relative_pointer(proxy, handle) { |_, _, event, _, _, _| handle_relative(event) })
        @gestures.attach(proxy, handle)
      end

      def handle_relative(event : Wayland::Protocol::ZwpRelativePointerV1::Event::RelativeMotion) : Nil
        return unless proxy = @proxy
        time = (event.utime_hi.to_u64 << 32) | event.utime_lo
        add { Window::Event::RelativeMotion.new(@seat, time, event.dx, event.dy, event.dx_unaccel, event.dy_unaccel) }
        flush if proxy.version < 5
      end

      # Applies the pointer mode of *window*. A closed window only loses its hold.
      def constrain(window : Window) : Nil
        @constraints.delete(window).try(&.destroy)
        # That told the window, whose handler may have set another mode or closed it.
        return if window.closed? || window.pointer_mode.free? || @constraints.has_key?(window)
        return unless (proxy = @proxy) && (handle = @handle)
        constraint = PointerConstraint.new(@seat, window, window.pointer_mode)
        @constraints[window] = constraint
        constraint.attach(proxy, handle)
      end

      def hint(window : Window, x : Float64, y : Float64) : Bool
        @constraints[window]?.try(&.hint(x, y)) || false
      end

      def handle(event : Wayland::Protocol::WlPointer::Event) : Nil
        return unless @proxy
        case event
        when Wayland::Protocol::WlPointer::Event::Enter
          @window = @seat.app.window_for(event.surface)
          @enter_serial = event.serial
          @x, @y = event.surface_x, event.surface_y
          apply_cursor
          add { Window::Event::PointerEntered.new(@seat, @x, @y) }
        when Wayland::Protocol::WlPointer::Event::Leave
          leave
        when Wayland::Protocol::WlPointer::Event::Motion
          @x, @y = event.surface_x, event.surface_y
          add { Window::Event::PointerMoved.new(@seat, event.time, @x, @y) }
        when Wayland::Protocol::WlPointer::Event::Warp
          @x, @y = event.surface_x, event.surface_y
          add { Window::Event::PointerMoved.new(@seat, @scroll.time, @x, @y) }
        when Wayland::Protocol::WlPointer::Event::Button
          button(event)
        when Wayland::Protocol::WlPointer::Event::Axis
          @scroll.time = event.time
          @scroll.move(event.axis.raw, event.value)
        when Wayland::Protocol::WlPointer::Event::AxisSource
          @scroll.source = ScrollSource.from_value?(event.axis_source.raw.to_i + 1) || ScrollSource::Unknown
        when Wayland::Protocol::WlPointer::Event::AxisStop
          @scroll.time = event.time
          @scroll.stopped = @scroll.pending = true
        when Wayland::Protocol::WlPointer::Event::AxisDiscrete
          @scroll.step(event.axis.raw, event.discrete.to_f)
        when Wayland::Protocol::WlPointer::Event::AxisValue120
          @scroll.step120(event.axis.raw, event.value120.to_f)
        when Wayland::Protocol::WlPointer::Event::AxisRelativeDirection
          @scroll.inverted = event.direction.raw == 1
        when Wayland::Protocol::WlPointer::Event::Frame
          flush
        end
        flush if (proxy = @proxy) && proxy.version < 5
      end

      def refresh_cursor(window : Window) : Nil
        apply_cursor if @window.same?(window)
      end

      def cursor_deadline : Time::Instant?
        @cursor.try(&.deadline)
      end

      def advance_cursor(now : Time::Instant) : Bool
        @cursor.try(&.advance(now)) || false
      end

      def forget(window : Window) : Nil
        if @window.same?(window)
          @window = nil
          @cursor.try(&.stop)
        end
        @press = nil if @press.try(&.window.same?(window))
        @clicks.forget(window)
        @gestures.forget(window)
      end

      def destroy : Nil
        leave
        flush
        return unless proxy = @proxy
        @proxy = nil
        @cursor.try(&.destroy)
        @cursor = nil
        @relative.try(&.destroy)
        @relative = nil
        @gestures.destroy
        constraints = @constraints.values
        @constraints.clear
        constraints.each(&.destroy)
        proxy.release if proxy.version >= 3
      end

      private def button(event : Wayland::Protocol::WlPointer::Event::Button) : Nil
        button = MouseButton.new(event.button)
        if event.state.raw == 1
          @buttons << event.button
          @window.try { |window| @seat.app.pressed(window) }
          if window = @window
            @press = @seat.record_press(window, event.serial)
            clicks = @clicks.press(window, event.button, event.time, @x, @y, @seat.app.double_click_time)
            add { Window::Event::ButtonPressed.new(@seat, event.time, button, @x, @y, clicks) }
          end
        else
          @buttons.delete(event.button)
          release_press if @buttons.empty?
          add { Window::Event::ButtonReleased.new(@seat, event.time, button, @x, @y) }
        end
      end

      private def leave : Nil
        flush_scroll
        add { Window::Event::PointerLeft.new(@seat) }
        @window = nil
        @cursor.try(&.stop)
        @buttons.clear
        release_press
      end

      private def release_press : Nil
        @press.try(&.held = false)
      end

      private def add(& : -> Window::Event::Any) : Nil
        if window = @window
          @batch.add(window, yield)
        end
      end

      private def flush : Nil
        flush_scroll
        @batch.deliver
      end

      private def flush_scroll : Nil
        scroll, @scroll = @scroll, Scroll.new
        return unless scroll.pending?
        add do
          Window::Event::Scrolled.new(@seat, scroll.time, @x, @y,
            scroll.distance[1], scroll.distance[0], scroll.steps(1), scroll.steps(0),
            scroll.source, scroll.stopped?, scroll.inverted?)
        end
      end

      private def apply_cursor : Nil
        return unless (window = @window) && (proxy = @proxy)
        @cursor.try(&.apply(proxy, @enter_serial, window))
      end
    end

    # :nodoc:
    class KeyboardInput
      private record Repeat, code : UInt32, time : UInt32, started : Time::Instant, deadline : Time::Instant

      @proxy : Wayland::Protocol::WlKeyboard? = nil
      @xkb : XkbKeyboard? = XkbKeyboard.create
      @window : Window? = nil
      @repeat : Repeat? = nil
      # Used until the compositor sends its own, which it only does since version 4.
      @interval : Time::Span? = 40.milliseconds
      @delay = 400.milliseconds
      # Lets a menu opened by a key take the grab. Never moves or resizes.
      getter last_press : Press?

      def initialize(@seat : Seat)
      end

      def attach(@proxy : Wayland::Protocol::WlKeyboard) : Nil
      end

      def modifiers : Modifiers
        @xkb.try(&.modifiers) || Modifiers::None
      end

      def repeat_deadline : Time::Instant?
        @repeat.try(&.deadline)
      end

      def handle(event : Wayland::Protocol::WlKeyboard::Event) : Nil
        unless @proxy
          event.fd.close if event.is_a?(Wayland::Protocol::WlKeyboard::Event::Keymap)
          return
        end
        case event
        when Wayland::Protocol::WlKeyboard::Event::Keymap
          @repeat = nil
          begin
            if event.format.raw == 1
              @xkb.try(&.load(event.fd.fd, event.size))
            else
              @xkb.try(&.drop_keymap)
            end
          ensure
            event.fd.close
          end
        when Wayland::Protocol::WlKeyboard::Event::Enter
          @seat.selection_serial = event.serial
          @window = @seat.app.window_for(event.surface)
          @window.try(&.deliver(Window::Event::FocusGained.new(@seat)))
        when Wayland::Protocol::WlKeyboard::Event::Leave
          leave
        when Wayland::Protocol::WlKeyboard::Event::Key
          key(event)
        when Wayland::Protocol::WlKeyboard::Event::Modifiers
          before = modifiers
          @xkb.try(&.update(event.mods_depressed, event.mods_latched, event.mods_locked, event.group))
          unless modifiers == before
            @window.try(&.deliver(Window::Event::ModifiersChanged.new(@seat, modifiers)))
          end
        when Wayland::Protocol::WlKeyboard::Event::RepeatInfo
          @interval = event.rate > 0 ? 1.second / event.rate : nil
          @delay = event.delay.milliseconds
          @repeat = nil unless @interval
        end
      end

      # Repeats the held key if its time has come. After a stall this gives one
      # repeat, not one for every interval missed.
      def repeat_due(now : Time::Instant) : Bool
        return false unless (repeat = @repeat) && (interval = @interval) && now >= repeat.deadline
        @repeat = repeat.copy_with(deadline: now + interval)
        time = repeat.time &+ (now - repeat.started).total_milliseconds.to_u32!
        press(repeat.code, time, @xkb.try(&.keysym(repeat.code)) || 0_u32, @xkb.try(&.text(repeat.code)), true)
        true
      end

      def stop_repeat : Nil
        @repeat = nil
      end

      def forget(window : Window) : Nil
        @last_press = nil if @last_press.try(&.window.same?(window))
        return unless @window.same?(window)
        @window = nil
        @repeat = nil
      end

      def destroy : Nil
        leave
        @xkb.try(&.destroy)
        @xkb = nil
        if proxy = @proxy
          @proxy = nil
          proxy.release if proxy.version >= 3
        end
      end

      private def key(event : Wayland::Protocol::WlKeyboard::Event::Key) : Nil
        code = event.key
        case event.state.raw
        when 0
          @repeat = nil if @repeat.try(&.code) == code
          sym = @xkb.try(&.keysym(code)) || 0_u32
          @window.try(&.deliver(Window::Event::KeyReleased.new(@seat, event.time, Key.from_keysym(sym), modifiers, code, sym, base_keysym(code))))
        when 1
          sym, text = @xkb.try(&.press(code)) || {0_u32, nil}
          if (interval = @interval) && @window && @xkb.try(&.repeats?(code))
            now = App.now
            @repeat = Repeat.new(code, event.time, now, now + @delay)
          end
          @window.try { |window| @last_press = @seat.record_press(window, event.serial) }
          press(code, event.time, sym, text, false)
        when 2
          press(code, event.time, @xkb.try(&.keysym(code)) || 0_u32, @xkb.try(&.text(code)), true)
        end
      end

      private def base_keysym(code : UInt32) : UInt32
        @xkb.try(&.base_keysym(code)) || 0_u32
      end

      private def press(code : UInt32, time : UInt32, sym : UInt32, text : String?, repeated : Bool) : Nil
        @window.try(&.deliver(Window::Event::KeyPressed.new(@seat, time, Key.from_keysym(sym), text, modifiers, code, sym, repeated, base_keysym(code))))
      end

      private def leave : Nil
        @repeat = nil
        @xkb.try(&.reset_compose)
        window, @window = @window, nil
        window.try(&.deliver(Window::Event::FocusLost.new(@seat)))
      end
    end

    # :nodoc:
    # Counts presses that belong together. Leaving the window does not reset the
    # count, because an interactive move started by the first press does that.
    class ClickCounter
      # How far the pointer may stray between two presses, in logical pixels.
      SLOP = 4.0

      @window : Window? = nil
      @button = 0_u32
      @time = 0_u32
      @x = 0.0
      @y = 0.0
      @count = 0

      def press(window : Window, button : UInt32, time : UInt32, x : Float64, y : Float64, limit : Time::Span) : Int32
        # The millisecond clock of the compositor wraps around.
        continues = @window.same?(window) && @button == button &&
                    (time &- @time) <= limit.total_milliseconds &&
                    (x - @x).abs <= SLOP && (y - @y).abs <= SLOP
        @window, @button, @time, @x, @y = window, button, time, x, y
        @count = continues ? @count &+ 1 : 1
      end

      def forget(window : Window) : Nil
        @window = nil if @window.same?(window)
      end
    end

    # :nodoc:
    class TouchInput
      getter press : Press? = nil

      @proxy : Wayland::Protocol::WlTouch? = nil
      # Only `down` names a surface; later events of the point go to the same window.
      @points = {} of Int32 => Window
      @batch = InputBatch.new

      def initialize(@seat : Seat)
      end

      def attach(@proxy : Wayland::Protocol::WlTouch) : Nil
      end

      def handle(event : Wayland::Protocol::WlTouch::Event) : Nil
        return unless @proxy
        case event
        when Wayland::Protocol::WlTouch::Event::Down
          return unless window = @seat.app.window_for(event.surface)
          @seat.app.pressed(window)
          return if window.closed?
          @points[event.id] = window
          @press = @seat.record_press(window, event.serial)
          @batch.add(window, Window::Event::TouchDown.new(@seat, event.time, event.id, event.x, event.y))
        when Wayland::Protocol::WlTouch::Event::Up
          add(event.id) { Window::Event::TouchUp.new(@seat, event.time, event.id) }
          @points.delete(event.id)
          @press.try(&.held = false) if @points.empty?
        when Wayland::Protocol::WlTouch::Event::Motion
          add(event.id) { Window::Event::TouchMoved.new(@seat, event.time, event.id, event.x, event.y) }
        when Wayland::Protocol::WlTouch::Event::Shape
          add(event.id) { Window::Event::TouchShaped.new(@seat, event.id, event.major, event.minor) }
        when Wayland::Protocol::WlTouch::Event::Orientation
          add(event.id) { Window::Event::TouchTurned.new(@seat, event.id, event.orientation) }
        when Wayland::Protocol::WlTouch::Event::Cancel
          cancel
        when Wayland::Protocol::WlTouch::Event::Frame
          @batch.deliver
        end
      end

      def forget(window : Window) : Nil
        @points.reject! { |_, target| target.same?(window) }
        @press = nil if @press.try(&.window.same?(window))
      end

      def destroy : Nil
        cancel
        if proxy = @proxy
          @proxy = nil
          proxy.release if proxy.version >= 3
        end
      end

      private def cancel : Nil
        windows = @points.values.uniq!(&.object_id)
        @points.clear
        @press.try(&.held = false)
        windows.each { |window| @batch.add(window, Window::Event::TouchCancelled.new(@seat)) }
        @batch.deliver
      end

      private def add(id : Int32, & : -> Window::Event::Any) : Nil
        if window = @points[id]?
          @batch.add(window, yield)
        end
      end
    end
  end
end
