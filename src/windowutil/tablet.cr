module WindowUtil
  class Window
    # A drawing tablet connected to a seat.
    class TabletDevice
      # Name the hardware reports, empty when it has none.
      getter name = ""

      # USB vendor id, 0 when unknown.
      getter vendor_id = 0_u32

      # USB product id, 0 when unknown.
      getter product_id = 0_u32

      # Device node of the tablet, such as `/dev/input/event7`.
      getter path : String? = nil

      # :nodoc:
      getter proxy : Wayland::Protocol::ZwpTabletV2

      # :nodoc:
      def initialize(@proxy)
      end

      # :nodoc:
      def handle(event) : Nil
        case event
        when Wayland::Protocol::ZwpTabletV2::Event::Name then @name = event.name
        when Wayland::Protocol::ZwpTabletV2::Event::Path then @path ||= event.path
        when Wayland::Protocol::ZwpTabletV2::Event::Id
          @vendor_id = event.vid
          @product_id = event.pid
        end
      end
    end

    # A pen, eraser or other tool used on a tablet.
    #
    # The same object is reported for as long as the compositor knows the tool,
    # so it can key per-tool state such as a brush.
    class TabletTool
      private enum Action
        Enter
        Leave
        Press
        Release
        ButtonPress
        ButtonRelease
        Scroll
      end

      private record Step, action : Action, window : Window, button = 0_u32, degrees = 0.0, clicks = 0

      # What the tool is.
      getter kind = TabletToolKind::Pen

      # Axes the tool reports.
      getter features = TabletFeatures::None

      # Serial number that identifies the physical tool, 0 when it has none.
      getter hardware_serial = 0_u64

      # Tablet the tool is on, or was last on.
      getter tablet : TabletDevice? = nil

      # :nodoc:
      getter proxy : Wayland::Protocol::ZwpTabletToolV2

      # :nodoc:
      getter tip : Press? = nil

      # :nodoc:
      getter button : Press? = nil

      @cursor : CursorDevice
      @window : Window? = nil
      @serial = 0_u32
      @time = 0_u32
      @x = 0.0
      @y = 0.0
      @axes = TabletAxes.new
      @moved = false

      # :nodoc:
      def initialize(@input : TabletInput, @proxy)
        @steps = [] of Step
        app = @input.seat.app
        @cursor = CursorDevice.new(app, app.cursor_shapes.try(&.get_tablet_tool_v2(@proxy, Wayland::NoopData.new)))
      end

      # :nodoc:
      def handle(event) : Nil
        case event
        when Wayland::Protocol::ZwpTabletToolV2::Event::Type
          @kind = TabletToolKind.from_value?(event.tool_type.raw) || TabletToolKind::Pen
        when Wayland::Protocol::ZwpTabletToolV2::Event::HardwareSerial
          @hardware_serial = (event.hardware_serial_hi.to_u64 << 32) | event.hardware_serial_lo
        when Wayland::Protocol::ZwpTabletToolV2::Event::Capability
          raw = event.capability.raw
          @features |= TabletFeatures.new(1 << (raw - 1)) if 1 <= raw <= 6
        when Wayland::Protocol::ZwpTabletToolV2::Event::ProximityIn
          enter(event)
        when Wayland::Protocol::ZwpTabletToolV2::Event::ProximityOut
          leave
        when Wayland::Protocol::ZwpTabletToolV2::Event::Down
          if press = press(event.serial)
            @tip = press
            step(:press)
          end
        when Wayland::Protocol::ZwpTabletToolV2::Event::Up
          @tip.try { |press| press.held = false }
          step(:release)
        when Wayland::Protocol::ZwpTabletToolV2::Event::Button
          press_button(event)
        when Wayland::Protocol::ZwpTabletToolV2::Event::Motion
          @x = event.x
          @y = event.y
          @moved = true
        when Wayland::Protocol::ZwpTabletToolV2::Event::Pressure
          axes(pressure: event.pressure / 65535)
        when Wayland::Protocol::ZwpTabletToolV2::Event::Distance
          axes(distance: event.distance / 65535)
        when Wayland::Protocol::ZwpTabletToolV2::Event::Tilt
          axes(tilt_x: event.tilt_x, tilt_y: event.tilt_y)
        when Wayland::Protocol::ZwpTabletToolV2::Event::Rotation
          axes(rotation: event.degrees)
        when Wayland::Protocol::ZwpTabletToolV2::Event::Slider
          axes(slider: event.position / 65535)
        when Wayland::Protocol::ZwpTabletToolV2::Event::Wheel
          if window = @window
            @steps << Step.new(:scroll, window, degrees: event.degrees, clicks: event.clicks)
          end
        when Wayland::Protocol::ZwpTabletToolV2::Event::Frame
          frame(event.time)
        end
      end

      # :nodoc:
      def refresh_cursor(window : Window) : Nil
        apply_cursor(window) if @window.same?(window)
      end

      # :nodoc:
      def forget(window : Window) : Nil
        @steps.reject!(&.window.same?(window))
        if @window.same?(window)
          @window = nil
          @cursor.stop
        end
        @tip = nil if @tip.try(&.window.same?(window))
        @button = nil if @button.try(&.window.same?(window))
      end

      # :nodoc:
      def cursor_deadline : Time::Instant?
        @cursor.deadline
      end

      # :nodoc:
      def advance_cursor(now : Time::Instant) : Bool
        @cursor.advance(now)
      end

      # Ends the tool's stay on its window and destroys its objects.
      #
      # :nodoc:
      def destroy : Nil
        leave
        frame(@time)
        @cursor.destroy
        @proxy.destroy
      end

      private def enter(event) : Nil
        @tablet = @input.device(event.tablet)
        @serial = event.serial
        @axes = TabletAxes.new
        @window = window = @input.seat.app.window_for(event.surface)
        return unless window
        apply_cursor(window)
        step(:enter)
      end

      private def leave : Nil
        step(:leave)
        @tip.try { |press| press.held = false }
        @button.try { |press| press.held = false }
        @window = nil
        @cursor.stop
      end

      private def press_button(event) : Nil
        if event.state.raw == 1
          return unless press = press(event.serial)
          @button = press
          step(:button_press, event.button)
        else
          @button.try { |press| press.held = false }
          step(:button_release, event.button)
        end
      end

      # A press may dismiss menus, and a handler of that may close the window.
      private def press(serial : UInt32) : Press?
        return unless window = @window
        @input.seat.app.pressed(window)
        @input.seat.record_press(window, serial) unless window.closed?
      end

      private def step(action : Action, button : UInt32 = 0_u32) : Nil
        if window = @window
          @steps << Step.new(action, window, button)
        end
      end

      private def axes(**changes) : Nil
        @axes = @axes.copy_with(**changes)
        @moved = true
      end

      private def apply_cursor(window : Window) : Nil
        @cursor.apply(@proxy, @serial, window)
      end

      private def frame(time : UInt32) : Nil
        @time = time
        @steps.each { |step| report(step) }
        @steps.clear
        if window = @window
          report_motion(window)
        end
        @moved = false
        @input.batch.deliver
      end

      private def report(step : Step) : Nil
        window = step.window
        seat = @input.seat
        # Entering carries the position itself, and leaving has none.
        if step.action.enter? || step.action.leave?
          @moved = false
        else
          report_motion(window)
        end

        event = case step.action
                in .enter?          then Event::TabletEntered.new(seat, @time, self, @x, @y, @axes)
                in .leave?          then Event::TabletLeft.new(seat, @time, self)
                in .press?          then Event::TabletPressed.new(seat, @time, self, @x, @y, @axes)
                in .release?        then Event::TabletReleased.new(seat, @time, self, @x, @y, @axes)
                in .button_press?   then Event::TabletButtonPressed.new(seat, @time, self, StylusButton.new(step.button), @x, @y)
                in .button_release? then Event::TabletButtonReleased.new(seat, @time, self, StylusButton.new(step.button), @x, @y)
                in .scroll?         then Event::TabletScrolled.new(seat, @time, self, step.degrees, step.clicks)
                end
        @input.batch.add(window, event)
      end

      private def report_motion(window : Window) : Nil
        return unless @moved
        @moved = false
        @input.batch.add(window, Event::TabletMoved.new(@input.seat, @time, self, @x, @y, @axes))
      end
    end

    # The buttons, rings, strips and dials on a tablet.
    class TabletPad
      # Device node of the pad, such as `/dev/input/event8`.
      getter path : String? = nil

      # Number of buttons.
      getter buttons = 0

      # Number of touch rings.
      getter rings = 0

      # Number of touch strips.
      getter strips = 0

      # Number of dials.
      getter dials = 0

      # Number of groups, each with a mode of its own.
      getter groups = 0

      # :nodoc:
      getter proxy : Wayland::Protocol::ZwpTabletPadV2

      # :nodoc:
      property window : Window? = nil

      # :nodoc:
      property time = 0_u32

      # :nodoc:
      def initialize(@proxy)
      end

      # :nodoc:
      def path=(@path : String?)
      end

      # :nodoc:
      def buttons=(@buttons : Int32)
      end

      {% for control in %w[group ring strip dial] %}
        # Counts one more and returns its index.
        #
        # :nodoc:
        def add_{{control.id}} : Int32
          (@{{control.id}}s += 1) - 1
        end
      {% end %}
    end

    # Tablets, tools and pads of one seat.
    #
    # :nodoc:
    class TabletInput
      private class Control(T)
        getter proxy : T
        getter pad : TabletPad
        getter index : Int32
        property value : Float64? = nil
        property? changed = false
        property? finger = false

        def initialize(@proxy : T, @pad, @index)
        end
      end

      getter seat : Seat
      getter batch = InputBatch.new

      @proxy : Wayland::Protocol::ZwpTabletSeatV2? = nil

      def initialize(@seat)
        @devices = {} of Wayland::Protocol::ZwpTabletV2 => TabletDevice
        @tools = {} of Wayland::Protocol::ZwpTabletToolV2 => TabletTool
        @pads = {} of Wayland::Protocol::ZwpTabletPadV2 => TabletPad
        @groups = {} of Wayland::Protocol::ZwpTabletPadGroupV2 => Control(Wayland::Protocol::ZwpTabletPadGroupV2)
        @rings = {} of Wayland::Protocol::ZwpTabletPadRingV2 => Control(Wayland::Protocol::ZwpTabletPadRingV2)
        @strips = {} of Wayland::Protocol::ZwpTabletPadStripV2 => Control(Wayland::Protocol::ZwpTabletPadStripV2)
        @dials = {} of Wayland::Protocol::ZwpTabletPadDialV2 => Control(Wayland::Protocol::ZwpTabletPadDialV2)
      end

      def attach(manager : Wayland::Protocol::ZwpTabletManagerV2, seat : Wayland::Protocol::WlSeat, handle : Wayland::QueueHandle(App)) : Nil
        input = self
        @proxy = manager.get_tablet_seat(seat, handle, seat_children) do |_, _, event, _, _, _|
          input.handle(event)
        end
      end

      def device(proxy : Wayland::Protocol::ZwpTabletV2?) : TabletDevice?
        @devices[proxy]? if proxy
      end

      def each_press(& : Press ->) : Nil
        @tools.each_value do |tool|
          tool.tip.try { |press| yield press }
          tool.button.try { |press| yield press }
        end
      end

      def refresh_cursor(window : Window) : Nil
        @tools.each_value(&.refresh_cursor(window))
      end

      def cursor_deadline : Time::Instant?
        @tools.values.compact_map(&.cursor_deadline).min?
      end

      def advance_cursor(now : Time::Instant) : Bool
        moved = false
        @tools.each_value { |tool| moved = true if tool.advance_cursor(now) }
        moved
      end

      def forget(window : Window) : Nil
        @tools.each_value(&.forget(window))
        @pads.each_value { |pad| pad.window = nil if pad.window.same?(window) }
      end

      def destroy : Nil
        @tools.values.each { |tool| remove_tool(tool.proxy) }
        @pads.values.each { |pad| remove_pad(pad) }
        @devices.each_value(&.proxy.destroy)
        @devices.clear
        @proxy.try(&.destroy)
        @proxy = nil
      end

      def handle(event) : Nil
        case event
        when Wayland::Protocol::ZwpTabletSeatV2::Event::TabletAdded
          @devices[event.id] = TabletDevice.new(event.id)
        when Wayland::Protocol::ZwpTabletSeatV2::Event::ToolAdded
          @tools[event.id] = TabletTool.new(self, event.id)
        when Wayland::Protocol::ZwpTabletSeatV2::Event::PadAdded
          @pads[event.id] = TabletPad.new(event.id)
        end
      end

      def handle_device(proxy : Wayland::Protocol::ZwpTabletV2, event) : Nil
        if event.is_a?(Wayland::Protocol::ZwpTabletV2::Event::Removed)
          @devices.delete(proxy).try(&.proxy.destroy)
        else
          @devices[proxy]?.try(&.handle(event))
        end
      end

      def handle_tool(proxy : Wayland::Protocol::ZwpTabletToolV2, event) : Nil
        if event.is_a?(Wayland::Protocol::ZwpTabletToolV2::Event::Removed)
          remove_tool(proxy)
        else
          @tools[proxy]?.try(&.handle(event))
        end
      end

      def handle_pad(proxy : Wayland::Protocol::ZwpTabletPadV2, event) : Nil
        return unless pad = @pads[proxy]?
        case event
        when Wayland::Protocol::ZwpTabletPadV2::Event::Group
          @groups[event.pad_group] = Control.new(event.pad_group, pad, pad.add_group)
        when Wayland::Protocol::ZwpTabletPadV2::Event::Path
          pad.path = event.path
        when Wayland::Protocol::ZwpTabletPadV2::Event::Buttons
          pad.buttons = event.buttons.to_i
        when Wayland::Protocol::ZwpTabletPadV2::Event::Enter
          pad.window = @seat.app.window_for(event.surface)
          report(pad, Event::PadEntered.new(@seat, pad))
        when Wayland::Protocol::ZwpTabletPadV2::Event::Leave
          leave_pad(pad)
        when Wayland::Protocol::ZwpTabletPadV2::Event::Button
          pressed = event.state.raw == 1
          button = event.button.to_i
          if pressed
            report(pad, Event::PadButtonPressed.new(@seat, event.time, pad, button))
          else
            report(pad, Event::PadButtonReleased.new(@seat, event.time, pad, button))
          end
        when Wayland::Protocol::ZwpTabletPadV2::Event::Removed
          remove_pad(pad)
        end
      end

      def handle_group(proxy : Wayland::Protocol::ZwpTabletPadGroupV2, event) : Nil
        return unless group = @groups[proxy]?
        pad = group.pad
        case event
        when Wayland::Protocol::ZwpTabletPadGroupV2::Event::Ring
          @rings[event.ring] = Control.new(event.ring, pad, pad.add_ring)
        when Wayland::Protocol::ZwpTabletPadGroupV2::Event::Strip
          @strips[event.strip] = Control.new(event.strip, pad, pad.add_strip)
        when Wayland::Protocol::ZwpTabletPadGroupV2::Event::Dial
          @dials[event.dial] = Control.new(event.dial, pad, pad.add_dial)
        when Wayland::Protocol::ZwpTabletPadGroupV2::Event::ModeSwitch
          report(pad, Event::PadModeChanged.new(@seat, event.time, pad, group.index, event.mode.to_i))
        end
      end

      def handle_ring(proxy : Wayland::Protocol::ZwpTabletPadRingV2, event) : Nil
        return unless ring = @rings[proxy]?
        case event
        when Wayland::Protocol::ZwpTabletPadRingV2::Event::Source then ring.finger = event.source.raw == 1
        when Wayland::Protocol::ZwpTabletPadRingV2::Event::Angle  then change(ring, event.degrees)
        when Wayland::Protocol::ZwpTabletPadRingV2::Event::Stop   then change(ring, nil)
        when Wayland::Protocol::ZwpTabletPadRingV2::Event::Frame
          finish(ring) do |value, finger|
            Event::PadRingMoved.new(@seat, event.time, ring.pad, ring.index, value, finger)
          end
        end
      end

      def handle_strip(proxy : Wayland::Protocol::ZwpTabletPadStripV2, event) : Nil
        return unless strip = @strips[proxy]?
        case event
        when Wayland::Protocol::ZwpTabletPadStripV2::Event::Source   then strip.finger = event.source.raw == 1
        when Wayland::Protocol::ZwpTabletPadStripV2::Event::Position then change(strip, event.position / 65535)
        when Wayland::Protocol::ZwpTabletPadStripV2::Event::Stop     then change(strip, nil)
        when Wayland::Protocol::ZwpTabletPadStripV2::Event::Frame
          finish(strip) do |value, finger|
            Event::PadStripMoved.new(@seat, event.time, strip.pad, strip.index, value, finger)
          end
        end
      end

      def handle_dial(proxy : Wayland::Protocol::ZwpTabletPadDialV2, event) : Nil
        return unless dial = @dials[proxy]?
        case event
        when Wayland::Protocol::ZwpTabletPadDialV2::Event::Delta
          change(dial, (dial.value || 0.0) + event.value120 / 120)
        when Wayland::Protocol::ZwpTabletPadDialV2::Event::Frame
          finish(dial) do |value, _|
            Event::PadDialTurned.new(@seat, event.time, dial.pad, dial.index, value || 0.0)
          end
        end
      end

      private def change(control, value : Float64?) : Nil
        control.value = value
        control.changed = true
      end

      private def finish(control, &) : Nil
        if control.changed?
          report(control.pad, yield(control.value, control.finger?))
        end
        control.value = nil
        control.changed = false
        control.finger = false
      end

      private def report(pad : TabletPad, event) : Nil
        return unless window = pad.window
        @batch.add(window, event)
        @batch.deliver
      end

      private def leave_pad(pad : TabletPad) : Nil
        report(pad, Event::PadLeft.new(@seat, pad))
        pad.window = nil
      end

      private def remove_tool(proxy : Wayland::Protocol::ZwpTabletToolV2) : Nil
        @tools.delete(proxy).try(&.destroy)
      end

      private def remove_pad(pad : TabletPad) : Nil
        return unless @pads.delete(pad.proxy)
        leave_pad(pad)
        drop_controls(@rings, pad)
        drop_controls(@strips, pad)
        drop_controls(@dials, pad)
        drop_controls(@groups, pad)
        pad.proxy.destroy
      end

      private def drop_controls(controls, pad : TabletPad) : Nil
        controls.reject! do |proxy, control|
          next false unless control.pad.same?(pad)
          proxy.destroy
          true
        end
      end

      # The compositor creates every tablet object, so each parent has a
      # factory that supplies the handlers of its children by event opcode.
      private def seat_children
        input = self
        pad_children = self.pad_children
        ->(opcode : UInt16, handle : Wayland::QueueHandle(App)) : Wayland::ObjectData do
          case opcode
          when Wayland::Protocol::ZwpTabletSeatV2::EVT_TABLET_ADDED_OPCODE
            handle.make_data(Wayland::Protocol::ZwpTabletV2, Wayland::Protocol::ZwpTabletV2::Event, nil) do |_, proxy, event, _, _, _|
              input.handle_device(proxy, event)
            end
          when Wayland::Protocol::ZwpTabletSeatV2::EVT_TOOL_ADDED_OPCODE
            handle.make_data(Wayland::Protocol::ZwpTabletToolV2, Wayland::Protocol::ZwpTabletToolV2::Event, nil) do |_, proxy, event, _, _, _|
              input.handle_tool(proxy, event)
            end
          else
            handle.make_data(Wayland::Protocol::ZwpTabletPadV2, Wayland::Protocol::ZwpTabletPadV2::Event, nil, pad_children) do |_, proxy, event, _, _, _|
              input.handle_pad(proxy, event)
            end
          end
        end
      end

      protected def pad_children
        input = self
        group_children = self.group_children
        ->(_opcode : UInt16, handle : Wayland::QueueHandle(App)) : Wayland::ObjectData do
          handle.make_data(Wayland::Protocol::ZwpTabletPadGroupV2, Wayland::Protocol::ZwpTabletPadGroupV2::Event, nil, group_children) do |_, proxy, event, _, _, _|
            input.handle_group(proxy, event)
          end
        end
      end

      protected def group_children
        input = self
        ->(opcode : UInt16, handle : Wayland::QueueHandle(App)) : Wayland::ObjectData do
          case opcode
          when Wayland::Protocol::ZwpTabletPadGroupV2::EVT_RING_OPCODE
            handle.make_data(Wayland::Protocol::ZwpTabletPadRingV2, Wayland::Protocol::ZwpTabletPadRingV2::Event, nil) do |_, proxy, event, _, _, _|
              input.handle_ring(proxy, event)
            end
          when Wayland::Protocol::ZwpTabletPadGroupV2::EVT_STRIP_OPCODE
            handle.make_data(Wayland::Protocol::ZwpTabletPadStripV2, Wayland::Protocol::ZwpTabletPadStripV2::Event, nil) do |_, proxy, event, _, _, _|
              input.handle_strip(proxy, event)
            end
          else
            handle.make_data(Wayland::Protocol::ZwpTabletPadDialV2, Wayland::Protocol::ZwpTabletPadDialV2::Event, nil) do |_, proxy, event, _, _, _|
              input.handle_dial(proxy, event)
            end
          end
        end
      end
    end
  end
end
