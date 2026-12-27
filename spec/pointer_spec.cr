require "./input_rig"

private EXTRAS = MockCompositor::INPUT.merge({
  "zwp_pointer_constraints_v1"      => 1_u32,
  "zwp_pointer_gestures_v1"         => 3_u32,
  "zwp_relative_pointer_manager_v1" => 1_u32,
})

private LOCK    = "zwp_pointer_constraints_v1.lock_pointer"
private CONFINE = "zwp_pointer_constraints_v1.confine_pointer"

private alias Mode = WindowUtil::Window::PointerMode

private def names(rig) : Array(String)
  rig.mock.settle
  rig.mock.requests.map(&.name)
end

private def with_extras(&)
  with_rig(POINTER, EXTRAS) { |rig| yield rig }
end

describe WindowUtil::Window::PointerMode do
  it "delivers relative motion with the pointer frame" do
    with_extras do |rig|
      rig.enter_pointer
      rig.wait_events(1)
      seat = rig.app.seats.first
      rig.device("zwp_relative_pointer_v1", 0, 1_u32, 2_u32, 1.5, -2.0, 3.0, -4.0)
      rig.mock.settle
      rig.events.size.should eq(1)
      rig.pointer(5)
      rig.wait_events(2)
      time = (1_u64 << 32) | 2_u64
      rig.log.last.should eq({0, Event::RelativeMotion.new(seat, time, 1.5, -2.0, 3.0, -4.0)})
    end
  end

  it "locks the pointer and reports when the lock starts and ends" do
    with_extras do |rig|
      rig.enter_pointer
      rig.wait_events(1)
      seat = rig.app.seats.first
      rig.windows[0].pointer_mode = Mode::Locked
      rig.mock.wait(LOCK, 1).args[1].should eq(rig.surface(0))
      rig.device("zwp_locked_pointer_v1", 0)
      rig.wait_events(2)
      rig.log.last.should eq({0, Event::PointerModeChanged.new(seat, Mode::Locked)})
      rig.device("zwp_locked_pointer_v1", 1)
      rig.wait_events(3)
      rig.log.last.should eq({0, Event::PointerModeChanged.new(seat, Mode::Free)})
    end
  end

  it "replaces the constraint when the mode changes" do
    with_extras do |rig|
      window = rig.windows[0]
      window.pointer_mode = Mode::Locked
      window.pointer_mode = Mode::Locked
      window.pointer_mode = Mode::Confined
      rig.mock.wait(CONFINE, 1)
      sent = names(rig)
      sent.count(LOCK).should eq(1)
      sent.index!("zwp_locked_pointer_v1.destroy").should be < sent.index!(CONFINE)
      window.pointer_mode = Mode::Free
      rig.mock.wait("zwp_confined_pointer_v1.destroy", 1)
    end
  end

  it "reports a free pointer when an active constraint is dropped" do
    with_extras do |rig|
      seat = rig.app.seats.first
      rig.windows[0].pointer_mode = Mode::Confined
      rig.mock.wait(CONFINE, 1)
      rig.device("zwp_confined_pointer_v1", 0)
      rig.wait_events(1)
      rig.windows[0].pointer_mode = Mode::Free
      rig.wait_events(2)
      rig.log.last.should eq({0, Event::PointerModeChanged.new(seat, Mode::Free)})
    end
  end

  it "applies the mode to a pointer that appears later" do
    with_extras do |rig|
      rig.windows[1].pointer_mode = Mode::Locked
      rig.mock.wait(LOCK, 1)
      rig.seat(0_u32)
      rig.mock.wait("wl_pointer.release", 1)
      sent = names(rig)
      sent.index!("zwp_locked_pointer_v1.destroy").should be < sent.index!("wl_pointer.release")
      rig.seat(POINTER)
      rig.mock.wait(LOCK, 2).args[1].should eq(rig.surface(1))
    end
  end

  it "destroys the constraint before the surface" do
    with_extras do |rig|
      rig.windows[0].pointer_mode = Mode::Locked
      rig.mock.wait(LOCK, 1)
      rig.windows[0].close
      rig.mock.wait("wl_surface.destroy", 1)
      sent = names(rig)
      sent.index!("zwp_locked_pointer_v1.destroy").should be < sent.index!("wl_surface.destroy")
    end
  end

  it "sends a cursor hint only while a lock exists" do
    with_extras do |rig|
      window = rig.windows[0]
      window.hint_pointer(5.0, 6.0).should be_false
      window.pointer_mode = Mode::Locked
      window.hint_pointer(5.0, 6.0).should be_true
      rig.mock.wait("zwp_locked_pointer_v1.set_cursor_position_hint", 1).args.should eq([5_u32 * 256, 6_u32 * 256])
    end
  end

  it "raises when the compositor cannot constrain pointers" do
    with_rig(POINTER) do |rig|
      expect_raises(WindowUtil::Window::MissingProtocol) { rig.windows[0].pointer_mode = Mode::Locked }
      rig.windows[0].pointer_mode.should eq(Mode::Free)
      rig.windows[0].pointer_mode = Mode::Free
    end
  end
end

describe WindowUtil::Window::GestureInput do
  it "reports a swipe" do
    with_extras do |rig|
      seat = rig.app.seats.first
      rig.device("zwp_pointer_gesture_swipe_v1", 0, 1_u32, 100_u32, rig.surface(1), 3_u32)
      rig.device("zwp_pointer_gesture_swipe_v1", 1, 110_u32, 2.0, -1.0)
      rig.device("zwp_pointer_gesture_swipe_v1", 2, 2_u32, 120_u32, 0_u32)
      rig.wait_events(3)
      rig.log.should eq([
        {1, Event::SwipeStarted.new(seat, 100_u32, 3_u32)},
        {1, Event::SwipeMoved.new(seat, 110_u32, 2.0, -1.0)},
        {1, Event::SwipeEnded.new(seat, 120_u32, false)},
      ])
    end
  end

  it "reports a pinch with scale and rotation" do
    with_extras do |rig|
      seat = rig.app.seats.first
      rig.device("zwp_pointer_gesture_pinch_v1", 0, 1_u32, 100_u32, rig.surface(0), 2_u32)
      rig.device("zwp_pointer_gesture_pinch_v1", 1, 110_u32, 0.0, 1.0, 1.5, -10.0)
      rig.device("zwp_pointer_gesture_pinch_v1", 2, 2_u32, 120_u32, 1_u32)
      rig.wait_events(3)
      rig.log.should eq([
        {0, Event::PinchStarted.new(seat, 100_u32, 2_u32)},
        {0, Event::PinchMoved.new(seat, 110_u32, 0.0, 1.0, 1.5, -10.0)},
        {0, Event::PinchEnded.new(seat, 120_u32, true)},
      ])
    end
  end

  it "cancels a hold when the pointer goes away" do
    with_extras do |rig|
      rig.device("zwp_pointer_gesture_hold_v1", 0, 1_u32, 100_u32, rig.surface(0), 2_u32)
      rig.wait_events(1)
      rig.seat(0_u32)
      rig.wait_events(2)
      rig.events.last.as(Event::HoldEnded).cancelled.should be_true
    end
  end

  it "cancels the running gesture when another begins" do
    with_extras do |rig|
      rig.device("zwp_pointer_gesture_hold_v1", 0, 1_u32, 100_u32, rig.surface(0), 3_u32)
      rig.device("zwp_pointer_gesture_swipe_v1", 0, 2_u32, 110_u32, rig.surface(0), 3_u32)
      rig.wait_events(3)
      rig.events[1].as(Event::HoldEnded).cancelled.should be_true
      rig.events[2].should be_a(Event::SwipeStarted)
    end
  end

  it "drops the rest of a gesture whose window closed" do
    with_extras do |rig|
      rig.device("zwp_pointer_gesture_swipe_v1", 0, 1_u32, 100_u32, rig.surface(0), 3_u32)
      rig.wait_events(1)
      rig.windows[0].close
      rig.device("zwp_pointer_gesture_swipe_v1", 1, 110_u32, 2.0, 1.0)
      rig.device("zwp_pointer_gesture_swipe_v1", 2, 2_u32, 120_u32, 0_u32)
      rig.mock.settle
      rig.events.size.should eq(1)
    end
  end

  it "leaves hold out before version 3" do
    with_rig(POINTER, EXTRAS.merge({"zwp_pointer_gestures_v1" => 2_u32})) do |rig|
      sent = names(rig)
      sent.should contain("zwp_pointer_gestures_v1.get_pinch_gesture")
      sent.should_not contain("zwp_pointer_gestures_v1.get_hold_gesture")
    end
  end
end
