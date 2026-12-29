require "./input_rig"

private EXTRAS = MockCompositor::INPUT.merge({"zwp_tablet_manager_v2" => 2_u32})

private alias Axes = WindowUtil::Window::TabletAxes
private alias Stylus = WindowUtil::Window::StylusButton

# Announces a tablet and a pen, and returns their ids.
private def add_pen(rig) : {UInt32, UInt32}
  rig.mock.wait("zwp_tablet_manager_v2.get_tablet_seat")
  seat = rig.mock.object("zwp_tablet_seat_v2")
  tablet = rig.mock.introduce(seat, 0, "zwp_tablet_v2")
  rig.device("zwp_tablet_v2", 1, 0x56a_u32, 0x357_u32)
  rig.device("zwp_tablet_v2", 3)
  tool = rig.mock.introduce(seat, 1, "zwp_tablet_tool_v2")
  rig.device("zwp_tablet_tool_v2", 0, 0x141_u32)
  rig.device("zwp_tablet_tool_v2", 1, 1_u32, 2_u32)
  rig.device("zwp_tablet_tool_v2", 3, 1_u32)
  rig.device("zwp_tablet_tool_v2", 3, 2_u32)
  rig.device("zwp_tablet_tool_v2", 4)
  {tablet, tool}
end

private def tool(rig, opcode, *args) : Nil
  rig.device("zwp_tablet_tool_v2", opcode, *args)
end

# Brings the pen over a window at 10,20.
private def approach(rig, tablet, serial = 5_u32, index = 0) : Nil
  tool(rig, 6, serial, tablet, rig.surface(index))
  tool(rig, 10, 10.0, 20.0)
  tool(rig, 18, 100_u32)
end

describe WindowUtil::Window::TabletTool do
  it "reports a stroke with its tool and axes" do
    with_rig(0_u32, EXTRAS) do |rig|
      tablet, _ = add_pen(rig)
      approach(rig, tablet)
      tool(rig, 8, 6_u32)
      tool(rig, 11, 65535_u32)
      tool(rig, 13, 15.0, -30.0)
      tool(rig, 18, 110_u32)
      tool(rig, 10, 12.5, 21.0)
      tool(rig, 18, 120_u32)
      tool(rig, 9)
      tool(rig, 7)
      tool(rig, 18, 130_u32)
      rig.wait_events(6)

      seat = rig.app.seats.first
      entered = rig.events.first.as(Event::TabletEntered)
      pen = entered.tool
      {entered.time, entered.x, entered.y, entered.axes}.should eq({100, 10.0, 20.0, Axes.new})
      pen.kind.eraser?.should be_true
      pen.features.should eq(WindowUtil::Window::TabletFeatures::Tilt | WindowUtil::Window::TabletFeatures::Pressure)
      pen.hardware_serial.should eq(0x1_0000_0002_u64)
      device = pen.tablet.not_nil!
      {device.vendor_id, device.product_id}.should eq({0x56a, 0x357})

      axes = Axes.new(pressure: 1.0, tilt_x: 15.0, tilt_y: -30.0)
      rig.events[1..].should eq([
        Event::TabletMoved.new(seat, 110_u32, pen, 10.0, 20.0, axes),
        Event::TabletPressed.new(seat, 110_u32, pen, 10.0, 20.0, axes),
        Event::TabletMoved.new(seat, 120_u32, pen, 12.5, 21.0, axes),
        Event::TabletReleased.new(seat, 130_u32, pen, 12.5, 21.0, axes),
        Event::TabletLeft.new(seat, 130_u32, pen),
      ])
    end
  end

  it "reports stylus buttons and the wheel" do
    with_rig(0_u32, EXTRAS) do |rig|
      tablet, _ = add_pen(rig)
      approach(rig, tablet)
      tool(rig, 17, 6_u32, 0x14b_u32, 1_u32)
      tool(rig, 18, 110_u32)
      tool(rig, 17, 7_u32, 0x14b_u32, 0_u32)
      tool(rig, 16, 15.0, 1)
      tool(rig, 18, 120_u32)
      rig.wait_events(4)

      seat = rig.app.seats.first
      pen = rig.events.first.as(Event::TabletEntered).tool
      rig.events[1..].should eq([
        Event::TabletButtonPressed.new(seat, 110_u32, pen, Stylus::Lower, 10.0, 20.0),
        Event::TabletButtonReleased.new(seat, 120_u32, pen, Stylus::Lower, 10.0, 20.0),
        Event::TabletScrolled.new(seat, 120_u32, pen, 15.0, 1),
      ])
    end
  end

  it "sets the cursor with the serial of each approach" do
    with_rig(0_u32, EXTRAS) do |rig|
      tablet, _ = add_pen(rig)
      approach(rig, tablet, 5_u32)
      rig.mock.wait("wp_cursor_shape_device_v1.set_shape").args[0].should eq(5)
      tool(rig, 7)
      tool(rig, 18, 110_u32)
      approach(rig, tablet, 9_u32, 1)
      rig.mock.wait("wp_cursor_shape_device_v1.set_shape", 2).args[0].should eq(9)
    end
  end

  it "shows a cursor image" do
    with_rig(0_u32, EXTRAS) do |rig|
      rig.windows[0].cursor = WindowUtil::Window::CursorImage.new(8, 8, hotspot_x: 4, hotspot_y: 2) { }
      tablet, _ = add_pen(rig)
      approach(rig, tablet, 5_u32)
      args = rig.mock.wait("zwp_tablet_tool_v2.set_cursor").args
      args[0].should eq(5)
      args[1].should_not eq(0)
      args[2..].should eq([4, 2])
    end
  end

  it "starts a move from the tip" do
    with_rig(0_u32, EXTRAS) do |rig|
      tablet, _ = add_pen(rig)
      moved = nil
      rig.hook = ->(event : Event::Any) do
        moved = rig.windows[0].begin_move if event.is_a?(Event::TabletPressed)
        nil
      end
      approach(rig, tablet)
      tool(rig, 8, 77_u32)
      tool(rig, 18, 110_u32)
      rig.mock.wait("xdg_toplevel.move").args[1].should eq(77)
      moved.should be_true
    end
  end

  it "leaves the window when the tool is removed over it" do
    with_rig(0_u32, EXTRAS) do |rig|
      tablet, _ = add_pen(rig)
      approach(rig, tablet)
      rig.wait_events(1)
      tool(rig, 5)
      rig.mock.wait("zwp_tablet_tool_v2.destroy")
      rig.events.last.should be_a(Event::TabletLeft)
      rig.kinds.size.should eq(2)
    end
  end

  it "stays silent after its window closed" do
    with_rig(0_u32, EXTRAS) do |rig|
      tablet, _ = add_pen(rig)
      approach(rig, tablet)
      rig.wait_events(1)
      rig.windows[0].close
      tool(rig, 8, 6_u32)
      tool(rig, 18, 110_u32)
      tool(rig, 9)
      tool(rig, 7)
      tool(rig, 18, 120_u32)
      approach(rig, tablet, 9_u32, 1)
      rig.wait_events(2)
      rig.log.map(&.[0]).should eq([0, 1])
      rig.events.last.should be_a(Event::TabletEntered)
    end
  end
end

describe WindowUtil::Window::TabletPad do
  it "reports buttons, modes, rings, strips and dials" do
    with_rig(0_u32, EXTRAS) do |rig|
      tablet, _ = add_pen(rig)
      pad = rig.mock.introduce(rig.mock.object("zwp_tablet_seat_v2"), 2, "zwp_tablet_pad_v2")
      group = rig.mock.introduce(pad, 0, "zwp_tablet_pad_group_v2")
      rig.mock.introduce(group, 1, "zwp_tablet_pad_ring_v2")
      rig.mock.introduce(group, 2, "zwp_tablet_pad_strip_v2")
      rig.mock.introduce(group, 6, "zwp_tablet_pad_dial_v2")
      rig.device("zwp_tablet_pad_v2", 2, 8_u32)
      rig.device("zwp_tablet_pad_v2", 3)
      rig.device("zwp_tablet_pad_v2", 5, 4_u32, tablet, rig.surface)
      rig.device("zwp_tablet_pad_v2", 4, 100_u32, 3_u32, 1_u32)
      rig.device("zwp_tablet_pad_v2", 4, 110_u32, 3_u32, 0_u32)
      rig.device("zwp_tablet_pad_group_v2", 5, 120_u32, 5_u32, 2_u32)
      rig.device("zwp_tablet_pad_ring_v2", 0, 1_u32)
      rig.device("zwp_tablet_pad_ring_v2", 1, 90.0)
      rig.device("zwp_tablet_pad_ring_v2", 3, 130_u32)
      rig.device("zwp_tablet_pad_ring_v2", 2)
      rig.device("zwp_tablet_pad_ring_v2", 3, 140_u32)
      rig.device("zwp_tablet_pad_strip_v2", 1, 65535_u32)
      rig.device("zwp_tablet_pad_strip_v2", 3, 150_u32)
      rig.device("zwp_tablet_pad_dial_v2", 0, 240)
      rig.device("zwp_tablet_pad_dial_v2", 1, 160_u32)
      rig.device("zwp_tablet_pad_v2", 7)
      rig.mock.wait("zwp_tablet_pad_v2.destroy")

      seat = rig.app.seats.first
      device = rig.events.first.as(Event::PadEntered).pad
      {device.buttons, device.groups, device.rings, device.strips, device.dials}.should eq({8, 1, 1, 1, 1})
      rig.events[1..].should eq([
        Event::PadButtonPressed.new(seat, 100_u32, device, 3),
        Event::PadButtonReleased.new(seat, 110_u32, device, 3),
        Event::PadModeChanged.new(seat, 120_u32, device, 0, 2),
        Event::PadRingMoved.new(seat, 130_u32, device, 0, 90.0, true),
        Event::PadRingMoved.new(seat, 140_u32, device, 0, nil, false),
        Event::PadStripMoved.new(seat, 150_u32, device, 0, 1.0, false),
        Event::PadDialTurned.new(seat, 160_u32, device, 0, 2.0),
        Event::PadLeft.new(seat, device),
      ])
      %w[group ring strip dial].each do |part|
        rig.mock.wait("zwp_tablet_pad_#{part}_v2.destroy")
      end
    end
  end
end

describe WindowUtil::Window::App do
  it "leaves tablets alone when asked to" do
    mock = MockCompositor.new(MockCompositor::CORE.merge(EXTRAS))
    app = WindowUtil::Window::App.new(WindowUtil::Wayland::Connection.from_socket(mock.client), tablets: false)
    begin
      app.tablets.should be_nil
    ensure
      app.close
      mock.close
    end
    mock.requests.map(&.name).should_not contain("zwp_tablet_manager_v2.get_tablet_seat")
  end
end
