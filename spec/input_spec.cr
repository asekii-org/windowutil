require "./input_rig"

class WindowUtil::Window::CursorThemes
  class_property stub : Array(ThemedCursor)? = nil

  def find(shape : Cursor, scale : Float64) : Array(ThemedCursor)
    @@stub || previous_def
  end
end

# Makes *frames* the cursor theme's answer for every shape within the block.
private def stub_cursor_theme(frames : Array(WindowUtil::Window::ThemedCursor), &) : Nil
  WindowUtil::Window::CursorThemes.stub = frames
  yield
ensure
  WindowUtil::Window::CursorThemes.stub = nil
end

describe WindowUtil::Window::Seat do
  describe "pointer" do
    it "counts presses that belong together" do
      with_rig(POINTER) do |rig|
        rig.enter_pointer
        click = ->(time : UInt32, button : UInt32) do
          rig.pointer(3, 42, time, button, 1)
          rig.pointer(3, 43, time, button, 0)
          rig.pointer(5)
        end
        wrap = UInt32::MAX - 100
        click.call(wrap, LEFT.to_u32)
        click.call(wrap &+ 300, LEFT.to_u32)   # double, across the clock's end
        click.call(wrap &+ 600, LEFT.to_u32)   # triple
        click.call(wrap &+ 1001, LEFT.to_u32)  # too late
        click.call(wrap &+ 1100, RIGHT.to_u32) # other button
        rig.pointer(2, 1200, 13.0, 20.0)
        click.call(wrap &+ 1200, RIGHT.to_u32) # small move
        rig.pointer(2, 1300, 18.0, 20.0)
        click.call(wrap &+ 1300, RIGHT.to_u32) # large move
        rig.wait_events(17)
        rig.events.compact_map(&.as?(Event::ButtonPressed)).map(&.clicks).should eq([1, 2, 3, 1, 1, 2, 1])
      end
    end

    it "keeps counting after the first press lost the pointer" do
      with_rig(POINTER) do |rig|
        rig.app.double_click_time = 200.milliseconds
        rig.enter_pointer
        rig.pointer(3, 42, 0, LEFT, 1)
        rig.pointer(5)
        rig.pointer(1, 43, rig.surface)
        rig.pointer(5)
        rig.enter_pointer(serial: 44)
        rig.pointer(3, 45, 200, LEFT, 1)
        rig.pointer(5)
        rig.pointer(3, 46, 200, LEFT, 0)
        rig.pointer(3, 47, 401, LEFT, 1)
        rig.pointer(5)
        rig.wait_events(7)
        rig.events.compact_map(&.as?(Event::ButtonPressed)).map(&.clicks).should eq([1, 2, 1])
      end
    end

    it "sends a leave and an enter in one frame to their own windows" do
      with_rig(POINTER) do |rig|
        rig.enter_pointer
        rig.pointer(1, 2, rig.surface)
        rig.pointer(0, 3, rig.surface(1), 5.5, 6.0)
        rig.pointer(5)
        rig.wait_events(3)
        seat = rig.app.seats.first
        rig.log.should eq([
          {0, Event::PointerEntered.new(seat, 10.0, 20.0)},
          {0, Event::PointerLeft.new(seat)},
          {1, Event::PointerEntered.new(seat, 5.5, 6.0)},
        ])
      end
    end

    it "holds events back until the frame ends" do
      with_rig(POINTER) do |rig|
        rig.enter_pointer
        rig.wait_events(1)
        rig.pointer(2, 7, 30.0, 40.0)
        rig.mock.settle
        rig.log.size.should eq(1)
        rig.pointer(5)
        rig.wait_events(2)
        rig.events.last.should eq(Event::PointerMoved.new(rig.app.seats.first, 7_u32, 30.0, 40.0))
      end
    end

    it "merges one wheel step into one scroll" do
      with_rig(POINTER) do |rig|
        rig.enter_pointer
        rig.pointer(6, 0)
        rig.pointer(8, 0, 1)
        rig.pointer(9, 0, 120)
        rig.pointer(4, 9, 0, 15.0)
        rig.pointer(5)
        rig.wait_events(2)
        scroll = rig.events.last.as(Event::Scrolled)
        {scroll.dx, scroll.dy, scroll.steps_x, scroll.steps_y}.should eq({0.0, 15.0, 0.0, 1.0})
        scroll.source.wheel?.should be_true
        rig.log.size.should eq(2)
      end
    end

    it "sets the cursor with the serial of each enter" do
      with_rig(POINTER) do |rig|
        rig.windows[0].cursor = WindowUtil::Window::Cursor::Text
        rig.enter_pointer(serial: 5)
        shape = rig.mock.wait("wp_cursor_shape_device_v1.set_shape")
        shape.args.should eq([5_u32, WindowUtil::Window::Cursor::Text.value.to_u32])
        rig.pointer(1, 6, rig.surface)
        rig.enter_pointer(serial: 7)
        rig.mock.wait("wp_cursor_shape_device_v1.set_shape", 2).args[0].should eq(7)
      end
    end

    describe "without the cursor shape protocol" do
      it "shows shapes from the cursor theme" do
        with_rig(POINTER, {"wl_seat" => 10_u32}) do |rig|
          rig.enter_pointer(serial: 5)
          first = rig.mock.wait("wl_pointer.set_cursor").args
          first[0].should eq(5)
          first[1].should_not eq(0)
          rig.mock.settle
          names = rig.mock.requests.map(&.name)
          names[(names.index!("wl_pointer.set_cursor") + 1)..].first(4)
            .should eq(["wl_surface.set_buffer_scale", "wl_surface.attach", "wl_surface.damage_buffer", "wl_surface.commit"])
          rig.windows[0].cursor = nil
          rig.mock.wait("wl_pointer.set_cursor", 2).args[1].should eq(0)
          rig.mock.wait("wl_surface.destroy")
        end
      end

      it "animates the shapes of the cursor theme until the pointer leaves" do
        with_rig(POINTER, {"wl_seat" => 10_u32}) do |rig|
          frame = rig.app.cursor_themes.find(:default, 1.0)[0].copy_with(delay: 10.milliseconds)
          stub_cursor_theme([frame, frame]) do
            rig.enter_pointer(serial: 5)
            rig.mock.wait("wl_pointer.set_cursor")
            rig.mock.settle
            attached = rig.mock.requests.count(&.name.==("wl_surface.attach"))
            rig.mock.wait("wl_surface.attach", attached + 3)
            rig.mock.requests.count(&.name.==("wl_pointer.set_cursor")).should eq(1)
            rig.pointer(1, 6_u32, rig.surface)
            rig.pointer(5)
            rig.mock.settle
            attached = rig.mock.requests.count(&.name.==("wl_surface.attach"))
            sleep 60.milliseconds
            rig.mock.settle
            rig.mock.requests.count(&.name.==("wl_surface.attach")).should eq(attached)
          end
        end
      end

      it "shows an arrow without a cursor theme" do
        with_rig(POINTER, {"wl_seat" => 10_u32}) do |rig|
          stub_cursor_theme([] of WindowUtil::Window::ThemedCursor) do
            rig.windows[0].cursor = nil
            rig.enter_pointer(serial: 5)
            rig.mock.wait("wl_pointer.set_cursor").args[1].should eq(0)
            rig.windows[0].cursor = WindowUtil::Window::Cursor::Text
            rig.mock.wait("wl_pointer.set_cursor", 2).args[1].should_not eq(0)
          end
        end
      end

      it "replaces an image with a shape" do
        with_rig(POINTER, {"wl_seat" => 10_u32}) do |rig|
          rig.windows[0].cursor = WindowUtil::Window::CursorImage.new(8, 8) { }
          rig.enter_pointer(serial: 5)
          image = rig.mock.wait("wl_pointer.set_cursor").args[1]
          rig.windows[0].cursor = WindowUtil::Window::Cursor::Text
          rig.mock.wait("wl_pointer.set_cursor", 2).args[1].should_not eq(image)
          rig.mock.wait("wl_surface.destroy")
        end
      end

      it "loads the theme again when the scale changes" do
        with_rig(POINTER, {"wl_seat" => 10_u32}) do |rig|
          rig.enter_pointer(serial: 5)
          rig.mock.wait("wl_pointer.set_cursor")
          pools = rig.mock.requests.count(&.name.==("wl_shm.create_pool"))
          rig.mock.send(rig.created("wp_fractional_scale_manager_v1.get_fractional_scale", 0), 0, [240_u32])
          rig.mock.wait("wl_pointer.set_cursor", 2)
          rig.mock.settle
          rig.mock.requests.count(&.name.==("wl_shm.create_pool")).should be > pools
        end
      end
    end

    describe WindowUtil::Window::CursorImage do
      it "shows the picture on each enter" do
        with_rig(POINTER) do |rig|
          draws = 0
          rig.windows[0].cursor = WindowUtil::Window::CursorImage.new(24, 20, hotspot_x: 12, hotspot_y: 3) { draws += 1 }
          rig.enter_pointer(serial: 5)
          first = rig.mock.wait("wl_pointer.set_cursor").args
          first[0].should eq(5)
          first[1].should_not eq(0)
          first[2..].should eq([12, 3])
          rig.mock.settle
          names = rig.mock.requests.map(&.name)
          names[(names.index!("wl_pointer.set_cursor") + 1)..].first(3)
            .should eq(["wl_surface.attach", "wl_surface.damage_buffer", "wl_surface.commit"])
          rig.pointer(1, 6, rig.surface)
          rig.enter_pointer(serial: 7)
          second = rig.mock.wait("wl_pointer.set_cursor", 2).args
          second[0..1].should eq([7, first[1]])
          rig.mock.settle
          names = rig.mock.requests.map(&.name)
          names[(names.rindex!("wl_pointer.set_cursor") + 1)..].should contain("wl_surface.commit")
          draws.should eq(1)
        end
      end

      it "gives way to a shape" do
        with_rig(POINTER) do |rig|
          rig.windows[0].cursor = WindowUtil::Window::CursorImage.new(8, 8) { }
          rig.enter_pointer(serial: 5)
          rig.mock.wait("wl_pointer.set_cursor")
          rig.windows[0].cursor = WindowUtil::Window::Cursor::Text
          rig.mock.wait("wl_surface.destroy")
          names = rig.mock.requests.map(&.name)
          names.index!("wp_cursor_shape_device_v1.set_shape").should be < names.index!("wl_surface.destroy")
        end
      end

      it "draws again when the scale changes" do
        with_rig(POINTER) do |rig|
          sizes = [] of {Int32, Int32}
          rig.windows[0].cursor = WindowUtil::Window::CursorImage.new(24, 20) do |canvas|
            sizes << {canvas.pixel_width, canvas.pixel_height}
          end
          rig.enter_pointer(serial: 5)
          first = rig.mock.wait("wl_pointer.set_cursor").args[1]
          rig.mock.send(rig.created("wp_fractional_scale_manager_v1.get_fractional_scale", 0), 0, [180_u32])
          rig.mock.wait("wl_pointer.set_cursor", 2).args[1].should_not eq(first)
          rig.mock.wait("wl_surface.destroy")
          sizes.should eq([{24, 20}, {36, 30}])
        end
      end

      it "works without the cursor shape protocol" do
        with_rig(POINTER, {"wl_seat" => 10_u32}) do |rig|
          rig.windows[0].cursor = WindowUtil::Window::CursorImage.new(8, 8) { }
          rig.enter_pointer(serial: 5)
          rig.mock.wait("wl_pointer.set_cursor").args[1].should_not eq(0)
        end
      end

      it "refuses an empty size" do
        expect_raises(ArgumentError, "cursor size must be positive") do
          WindowUtil::Window::CursorImage.new(0, 8) { }
        end
      end
    end

    it "moves a window only while a button is held on it" do
      with_rig(POINTER) do |rig|
        rig.enter_pointer
        rig.wait_events(1)
        rig.windows[0].begin_move.should be_false
        rig.pointer(3, 42, 0, LEFT, 1)
        rig.pointer(5)
        rig.wait_events(2)
        rig.windows[1].begin_move.should be_false
        rig.windows[0].begin_move.should be_true
        rig.pointer(3, 43, 0, LEFT, 0)
        rig.pointer(5)
        rig.mock.wait("xdg_toplevel.move").args.should eq([rig.mock.object("wl_seat"), 42_u32])
        rig.wait_events(3)
        rig.windows[0].begin_move.should be_false
      end
    end

    it "delivers nothing more to a window closed by its handler" do
      with_rig(POINTER) do |rig|
        rig.hook = ->(event : Event::Any) { rig.windows[0].close if event.is_a?(Event::ButtonPressed) }
        rig.enter_pointer
        rig.pointer(3, 2, 0, RIGHT, 1)
        rig.pointer(2, 1, 1.0, 1.0)
        rig.pointer(5)
        rig.mock.wait("wl_surface.destroy")
        rig.pointer(3, 3, 0, RIGHT, 0)
        rig.pointer(5)
        rig.mock.settle
        rig.kinds.should eq(%w[PointerEntered ButtonPressed])
      end
    end

    it "ignores events for a device it could not release" do
      with_rig(POINTER, {"wl_seat" => 2_u32}) do |rig|
        rig.pointer(0, 1, rig.surface, 1.0, 1.0)
        rig.wait_events(1)
        rig.seat(0_u32)
        rig.wait_events(2)
        rig.pointer(2, 1, 2.0, 2.0)
        rig.mock.settle
        rig.kinds.should eq(%w[PointerEntered PointerLeft])
      end
    end
  end

  describe "keyboard" do
    it "translates keys with the current keymap" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A")
        rig.enter_keyboard
        rig.key(30, 1)
        rig.key(30, 0)
        rig.keyboard(4, 1, 1, 0, 0, 0)
        rig.key(30, 1)
        rig.key(30, 0)
        rig.load_keymap("q, Q")
        rig.key(30, 1)
        rig.wait_events(7)
        presses = rig.events.select(Event::KeyPressed)
        presses.map(&.text).should eq(["a", "A", "q"])
        presses.map(&.modifiers.shift?).should eq([false, true, false])
      end
    end

    it "reports the unshifted keysym next to the shifted one" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A")
        rig.enter_keyboard
        rig.keyboard(4, 1, 1, 0, 0, 0)
        rig.key(30, 1)
        rig.mock.wait_until("the key") { rig.events.any?(Event::KeyPressed) }
        press = rig.events.select(Event::KeyPressed).first
        press.keysym.should eq('A'.ord)
        press.base_keysym.should eq('a'.ord)
      end
    end

    it "reports Hyper and Meta only on modifiers of their own" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A", "virtual_modifiers Hyper = Mod3, Meta = Mod1;")
        rig.enter_keyboard
        rig.keyboard(4, 1, 32 | 8, 0, 0, 0)
        rig.key(30, 1)
        rig.mock.wait_until("the key") { rig.events.any?(Event::KeyPressed) }
        modifiers = rig.events.select(Event::KeyPressed).first.modifiers
        modifiers.hyper?.should be_true
        modifiers.alt?.should be_true
        modifiers.meta?.should be_false
      end
    end

    it "reports no presses for keys held on focus" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A")
        rig.enter_keyboard(30)
        rig.mock.settle
        rig.kinds.should eq(%w[FocusGained])
      end
    end

    it "repeats a held key until its release" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A")
        rig.keyboard(5, 100, 20)
        rig.enter_keyboard
        rig.key(30, 1)
        rig.wait_events(4)
        rig.key(30, 0)
        rig.mock.wait_until("the release") { rig.kinds.last == "KeyReleased" }
        count = rig.log.size
        rig.mock.settle
        rig.log.size.should eq(count)
        repeats = rig.events.select(Event::KeyPressed).skip(1)
        repeats.all? { |press| press.repeated && press.text == "a" }.should be_true
      end
    end

    it "does not repeat a key whose release waited behind a slow handler" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A")
        rig.keyboard(5, 100, 20)
        rig.hook = ->(event : Event::Any) do
          if event.is_a?(Event::KeyPressed) && !event.repeated
            rig.key(30, 0)
            stalled = Time.instant; while Time.instant - stalled < 60.milliseconds; end
          end
        end
        rig.enter_keyboard
        rig.key(30, 1)
        rig.mock.wait_until("the release") { rig.kinds.includes?("KeyReleased") }
        rig.mock.settle
        rig.kinds.should eq(%w[FocusGained KeyPressed KeyReleased])
      end
    end

    it "tells outside loops when the next repeat is due" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A")
        rig.keyboard(5, 1, 5000)
        rig.enter_keyboard
        rig.wait_events(1)
        rig.app.deadline.should be_nil
        rig.key(30, 1)
        rig.wait_events(2)
        rig.app.deadline.should_not be_nil
        rig.key(30, 0)
        rig.wait_events(3)
        rig.app.deadline.should be_nil
      end
    end

    it "leaves repeating to a compositor that turns it off" do
      with_rig(KEYBOARD) do |rig|
        rig.load_keymap("a, A")
        rig.keyboard(5, 0, 1)
        rig.enter_keyboard
        rig.key(30, 1)
        rig.mock.settle
        rig.log.size.should eq(2)
        rig.key(30, 2)
        rig.wait_events(3)
        rig.events.last.as(Event::KeyPressed).repeated.should be_true
      end
    end
  end

  describe "touch" do
    it "follows a point to the window it started on" do
      with_rig(TOUCH) do |rig|
        rig.touch(0, 1, 5, rig.surface(1), 3, 10.0, 11.0)
        rig.touch(3)
        rig.touch(2, 6, 3, 12.0, 13.0)
        rig.touch(1, 2, 7, 3)
        rig.touch(3)
        rig.wait_events(3)
        seat = rig.app.seats.first
        rig.log.should eq([
          {1, Event::TouchDown.new(seat, 5_u32, 3, 10.0, 11.0)},
          {1, Event::TouchMoved.new(seat, 6_u32, 3, 12.0, 13.0)},
          {1, Event::TouchUp.new(seat, 7_u32, 3)},
        ])
      end
    end

    it "forgets every point on cancel" do
      with_rig(TOUCH) do |rig|
        rig.touch(0, 1, 5, rig.surface, 1, 1.0, 1.0)
        rig.touch(0, 2, 5, rig.surface, 2, 2.0, 2.0)
        rig.touch(3)
        rig.touch(4)
        rig.touch(2, 6, 1, 3.0, 3.0)
        rig.touch(3)
        rig.mock.settle
        rig.kinds.should eq(%w[TouchDown TouchDown TouchCancelled])
      end
    end
  end

  it "ends focus when a device goes away" do
    with_rig(POINTER | KEYBOARD) do |rig|
      rig.enter_pointer
      rig.enter_keyboard
      rig.wait_events(2)
      rig.seat(0_u32)
      rig.mock.wait("wl_pointer.release")
      rig.mock.wait("wl_keyboard.release")
      rig.kinds.sort.should eq(%w[FocusGained FocusLost PointerEntered PointerLeft])
    end
  end

  it "follows seats that come and go" do
    with_rig(POINTER) do |rig|
      rig.mock.announce(100_u32, "wl_seat", 10_u32)
      rig.mock.wait_until("a second seat") { rig.app.seats.size == 2 }
      rig.mock.settle
      # "tv" and its terminator, padded to one word.
      rig.mock.send(rig.mock.object("wl_seat"), 1, [3_u32, 0x7674_u32])
      rig.mock.send(rig.mock.object("wl_seat"), 0, [POINTER])
      rig.mock.wait("wl_seat.get_pointer", 2)
      rig.enter_pointer
      rig.wait_events(1)
      second = rig.app.seats.last
      second.name.should eq("tv")
      rig.mock.withdraw(100_u32)
      rig.mock.wait("wl_seat.release")
      rig.app.seats.size.should eq(1)
      rig.events.should eq([Event::PointerEntered.new(second, 10.0, 20.0), Event::PointerLeft.new(second)])
    end
  end
end
