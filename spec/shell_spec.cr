require "./input_rig"

private alias Role = WindowUtil::Window::Role
private alias Placement = WindowUtil::Window::Placement
private alias Sides = WindowUtil::Window::Sides
private alias Style = WindowUtil::Window::Style

private LAYERS  = MockCompositor::INPUT.merge({"zwlr_layer_shell_v1" => 5_u32, "wl_output" => 4_u32})
private SUBS    = MockCompositor::INPUT.merge(MockCompositor::EFFECTS)
private PANELS  = LAYERS.merge(MockCompositor::SCALING).merge(MockCompositor::EFFECTS)
private LOCKING = MockCompositor::INPUT.merge({"ext_session_lock_manager_v1" => 1_u32, "wl_output" => 4_u32})

private LAYER_SURFACE = "zwlr_layer_shell_v1.get_layer_surface"
private LOCK_SURFACE  = "ext_session_lock_v1.get_lock_surface"

# Arguments of the newest request called *name*, as signed integers.
private def last(rig : Rig, name : String) : Array(Int32)
  rig.mock.wait(name)
  rig.mock.requests.select(&.name.==(name)).last.args.map(&.to_i32!)
end

private def commits(rig : Rig, surface : UInt32) : Int32
  rig.mock.requests.count { |request| request.name == "wl_surface.commit" && request.id == surface }
end

private def attached?(rig : Rig, surface : UInt32) : Bool
  rig.mock.requests.any? { |request| request.name == "wl_surface.attach" && request.id == surface && request.args[0] != 0 }
end

private def wait_attached(rig : Rig, surface : UInt32) : Nil
  rig.mock.wait_until("a buffer on #{surface}") { attached?(rig, surface) }
end

# Number of attaches on *surface*, with a buffer or without one.
private def attaches(rig : Rig, surface : UInt32, *, buffer : Bool) : Int32
  rig.mock.requests.count do |request|
    request.name == "wl_surface.attach" && request.id == surface && (request.args[0] != 0) == buffer
  end
end

# The newest subsurface of the first window.
private def subsurface(rig : Rig) : MockCompositor::Request
  rig.mock.settle
  rig.mock.requests.select { |request| request.name == "wl_subcompositor.get_subsurface" && request.args[2] == rig.surface }.last
end

# Configures the newest layer surface and returns its `wl_surface`.
private def show_layer(rig : Rig, width : Int32, height : Int32) : UInt32
  request = rig.mock.wait(LAYER_SURFACE)
  rig.mock.send(request.args[0], 0, [9_u32, width.to_u32, height.to_u32])
  wait_attached(rig, request.args[1])
  request.args[1]
end

# Encodes *text* as a wire string.
private def string(text : String) : Array(UInt32)
  size = text.bytesize + 1
  bytes = Bytes.new((size + 3) // 4 * 4)
  text.to_slice.copy_to(bytes)
  [size.to_u32] + bytes.each_slice(4).map { |word| IO::ByteFormat::SystemEndian.decode(UInt32, word.to_a.to_unsafe.to_slice(4)) }.to_a
end

describe WindowUtil::Window::Role::Layer do
  it "sends its options before the first commit" do
    with_rig(POINTER, LAYERS) do |rig|
      rig.open(Role::Layer.new(:overlay, anchors: Sides::Left | Sides::Top, margins: {1, 2, 3, 4},
        exclusive: 30, keyboard: :on_demand, namespace: "panel"), {200, 40})
      request = rig.mock.wait(LAYER_SURFACE)
      surface = request.args[1]
      rig.mock.wait_until("the first commit") { commits(rig, surface) == 1 }
      request.args[2].should eq(0)
      request.args[3].should eq(3)
      last(rig, "zwlr_layer_surface_v1.set_size").should eq([200, 40])
      last(rig, "zwlr_layer_surface_v1.set_anchor").should eq([5])
      last(rig, "zwlr_layer_surface_v1.set_exclusive_zone").should eq([30])
      last(rig, "zwlr_layer_surface_v1.set_margin").should eq([3, 2, 4, 1])
      last(rig, "zwlr_layer_surface_v1.set_keyboard_interactivity").should eq([2])
      attached?(rig, surface).should be_false
    end
  end

  it "stretches between opposite anchors and takes the configured size" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new(anchors: Sides::Left | Sides::Right | Sides::Top), {200, 40})
      last(rig, "zwlr_layer_surface_v1.set_size").should eq([0, 40])
      show_layer(rig, 1280, 40)
      {panel.width, panel.height}.should eq({1280, 40})
      last(rig, "zwlr_layer_surface_v1.ack_configure").should eq([9])
    end
  end

  it "keeps shadow and round corners off the edges it touches" do
    with_rig(POINTER, PANELS) do |rig|
      style = Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new)
      rig.open(Role::Layer.new(anchors: Sides::Left | Sides::Right | Sides::Top), {200, 40}, style)
      show_layer(rig, 1280, 40)
      rig.mock.wait_until("the shadow") { mapped_tiles(rig.mock).any? }
      rig.mock.settle
      tile_positions(rig.mock).all? { |x, y| x >= 0 && y >= 0 }.should be_true
    end
  end

  it "keeps shadow and round corners when margins hold it off the edges" do
    with_rig(POINTER, PANELS) do |rig|
      style = Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new)
      rig.open(Role::Layer.new(anchors: Sides::Left | Sides::Right | Sides::Top, margins: {8, 8, 8, 8}), {200, 40}, style)
      show_layer(rig, 1264, 40)
      rig.mock.wait_until("the shadow") { mapped_tiles(rig.mock).any? }
      rig.mock.settle
      tile_positions(rig.mock).any? { |x, _| x < 0 }.should be_true
      tile_positions(rig.mock).any? { |_, y| y < 0 }.should be_true
    end
  end

  it "rounds only the corners away from the edges it touches" do
    with_rig(POINTER, PANELS) do |rig|
      corners = nil
      panel = rig.open(Role::Layer.new(anchors: Sides::Left | Sides::Top), {200, 40}, Style.new(radius: 12))
      panel.on_render { |frame| corners = frame.corners }
      request = rig.mock.wait(LAYER_SURFACE)
      rig.mock.send(request.args[0], 0, [9_u32, 200_u32, 40_u32])
      rig.mock.wait_until("a frame") { !corners.nil? }
      radii = corners.not_nil!
      {radii.top_left, radii.top_right, radii.bottom_left, radii.bottom_right}.should eq({0, 0, 0, 12})
    end
  end

  it "asks for a new size and commits it" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new(anchors: Sides::Top), {200, 40})
      surface = show_layer(rig, 200, 40)
      before = commits(rig, surface)
      panel.resize(300, 60)
      rig.mock.wait("zwlr_layer_surface_v1.set_size", 2)
      last(rig, "zwlr_layer_surface_v1.set_size").should eq([300, 60])
      rig.mock.wait_until("the commit") { commits(rig, surface) > before }
    end
  end

  it "falls back to no keyboard where on-demand focus is missing" do
    with_rig(POINTER, LAYERS.merge({"zwlr_layer_shell_v1" => 3_u32})) do |rig|
      rig.open(Role::Layer.new(keyboard: :on_demand))
      last(rig, "zwlr_layer_surface_v1.set_keyboard_interactivity").should eq([0])
    end
  end

  it "opens on the chosen output" do
    with_rig(POINTER, LAYERS) do |rig|
      rig.open(Role::Layer.new(output: rig.app.outputs.first))
      rig.mock.wait(LAYER_SURFACE).args[2].should eq(rig.mock.object("wl_output"))
    end
  end

  it "stays until closed when its close block refuses" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new)
      panel.on_close { false }
      show_layer(rig, 200, 100)
      rig.mock.send(rig.created(LAYER_SURFACE), 1)
      rig.mock.wait_until("the dismissal") { rig.kinds == %w[Dismissed] }
      rig.mock.settle
      panel.closed?.should be_false
      rig.mock.names.should_not contain("zwlr_layer_surface_v1.destroy")
      panel.close
      rig.mock.wait("zwlr_layer_surface_v1.destroy")
    end
  end

  it "reports a close by the compositor and goes away" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new)
      show_layer(rig, 200, 100)
      rig.mock.send(rig.created(LAYER_SURFACE), 1)
      rig.mock.wait("zwlr_layer_surface_v1.destroy")
      rig.kinds.should eq(%w[Dismissed])
      panel.closed?.should be_true
    end
  end

  it "hosts popups" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new)
      show_layer(rig, 200, 100)
      rig.open(Role::Popup.tooltip(panel, Placement.at(5, 6)))
      popup = rig.mock.wait("xdg_surface.get_popup")
      popup.args[1].should eq(0)
      last(rig, "zwlr_layer_surface_v1.get_popup").should eq([popup.args[0].to_i32!])
    end
  end

  it "changes its options at runtime in one commit" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new(anchors: Sides::Top, margins: {1, 2, 3, 4}, exclusive: 40), {200, 40})
      surface = show_layer(rig, 200, 40)
      rig.mock.settle
      before = commits(rig, surface)
      panel.adjust_layer(level: :overlay, margins: {5, 6, 7, 8}, exclusive: 0, keyboard: :exclusive).should be_true
      rig.mock.wait_until("the commit") { commits(rig, surface) > before }
      last(rig, "zwlr_layer_surface_v1.set_layer").should eq([3])
      last(rig, "zwlr_layer_surface_v1.set_margin").should eq([7, 6, 8, 5])
      last(rig, "zwlr_layer_surface_v1.set_exclusive_zone").should eq([0])
      last(rig, "zwlr_layer_surface_v1.set_keyboard_interactivity").should eq([1])
      last(rig, "zwlr_layer_surface_v1.set_anchor").should eq([1])
    end
  end

  it "stretches when its anchors change" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new(anchors: Sides::Top), {200, 40})
      show_layer(rig, 200, 40)
      panel.adjust_layer(anchors: Sides::Left | Sides::Right | Sides::Top).should be_true
      rig.mock.wait("zwlr_layer_surface_v1.set_size", 2)
      last(rig, "zwlr_layer_surface_v1.set_size").should eq([0, 40])
    end
  end

  it "refuses a new level where the compositor cannot change it" do
    with_rig(POINTER, LAYERS.merge({"zwlr_layer_shell_v1" => 1_u32})) do |rig|
      panel = rig.open(Role::Layer.new(:top))
      show_layer(rig, 200, 100)
      panel.adjust_layer(level: :overlay, exclusive: 9).should be_false
      rig.mock.settle
      rig.log.should_not contain("zwlr_layer_surface_v1.set_layer")
      last(rig, "zwlr_layer_surface_v1.set_exclusive_zone").should eq([0])
      panel.adjust_layer(exclusive: 9).should be_true
    end
  end

  it "hides with its popups and ignores late configures" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new)
      surface = show_layer(rig, 200, 100)
      popup = rig.open(Role::Popup.tooltip(panel, Placement.at(5, 6)))
      panel.hide.should be_true
      panel.hide.should be_false
      panel.hidden?.should be_true
      popup.closed?.should be_true
      rig.mock.settle
      attaches(rig, surface, buffer: false).should eq(1)
      before = {commits(rig, surface), rig.log.count("zwlr_layer_surface_v1.ack_configure")}
      rig.mock.send(rig.created(LAYER_SURFACE), 0, [10_u32, 300_u32, 100_u32])
      rig.mock.settle
      {commits(rig, surface), rig.log.count("zwlr_layer_surface_v1.ack_configure")}.should eq(before)
    end
  end

  it "shows again with its current options once configured" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new(exclusive: 40))
      surface = show_layer(rig, 200, 100)
      panel.hide.should be_true
      panel.adjust_layer(exclusive: 12).should be_true
      rig.mock.settle
      drawn = attaches(rig, surface, buffer: true)
      panel.show.should be_true
      panel.show.should be_false
      request = rig.mock.wait(LAYER_SURFACE, 2)
      rig.mock.settle
      request.args[1].should eq(surface)
      last(rig, "zwlr_layer_surface_v1.set_exclusive_zone").should eq([12])
      attaches(rig, surface, buffer: true).should eq(drawn)
      rig.mock.send(request.args[0], 0, [11_u32, 200_u32, 100_u32])
      rig.mock.wait_until("a new frame") { attaches(rig, surface, buffer: true) > drawn }
      last(rig, "zwlr_layer_surface_v1.ack_configure").should eq([11])
      panel.hidden?.should be_false
    end
  end

  it "leaves other windows alone" do
    with_rig(POINTER, LAYERS) do |rig|
      rig.show
      window = rig.windows[0]
      {window.adjust_layer(exclusive: 1), window.hide, window.show, window.hidden?}.should eq({false, false, false, false})
    end
  end

  it "raises without the layer shell or for a disconnected output" do
    with_rig(POINTER) do |rig|
      expect_raises(WindowUtil::Window::MissingProtocol, "zwlr_layer_shell_v1") { rig.open(Role::Layer.new) }
    end
    with_rig(POINTER, LAYERS) do |rig|
      output = rig.app.outputs.first
      rig.mock.withdraw(output.global)
      rig.mock.wait_until("the output to go") { !output.connected? }
      expect_raises(WindowUtil::Wayland::Error, "output is disconnected") { rig.open(Role::Layer.new(output: output)) }
    end
  end
end

describe WindowUtil::Window::Role::Subsurface do
  it "draws at once and commits an idle parent" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      wait_attached(rig, rig.surface)
      rig.mock.settle
      before = commits(rig, rig.surface)
      rig.open(Role::Subsurface.new(rig.windows[0], 15, -4))
      rig.mock.wait_until("the subsurface") do
        rig.mock.requests.any? { |request| request.name == "wl_subcompositor.get_subsurface" && request.args[2] == rig.surface }
      end
      created = rig.mock.requests.reverse.find! { |request| request.name == "wl_subcompositor.get_subsurface" && request.args[2] == rig.surface }
      wait_attached(rig, created.args[1])
      position = rig.mock.requests.find! { |request| request.name == "wl_subsurface.set_position" && request.id == created.args[0] }
      position.args.map(&.to_i32!).should eq([15, -4])
      rig.mock.requests.any? { |request| request.name == "wl_subsurface.set_desync" && request.id == created.args[0] }.should be_true
      rig.mock.wait_until("the parent commit") { commits(rig, rig.surface) > before }
    end
  end

  it "moves with a commit of its parent" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      child = rig.open(Role::Subsurface.new(rig.windows[0]))
      rig.mock.settle
      before = commits(rig, rig.surface)
      child.move(30, 40)
      rig.mock.wait_until("the parent commit") { commits(rig, rig.surface) > before }
      last(rig, "wl_subsurface.set_position").should eq([30, 40])
    end
  end

  it "places popups relative to the window that holds it" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      wait_attached(rig, rig.surface)
      child = rig.open(Role::Subsurface.new(rig.windows[0], 30, 40))
      rig.open(Role::Popup.tooltip(child, Placement.below(1, 2, 80, 20)))
      rig.mock.wait("xdg_surface.get_popup").args[1].should eq(rig.created("xdg_wm_base.get_xdg_surface"))
      last(rig, "xdg_positioner.set_anchor_rect").should eq([31, 42, 80, 20])
    end
  end

  it "keeps a menu open when the press lands on its subsurface" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      wait_attached(rig, rig.surface)
      menu = rig.open(Role::Popup.menu(rig.windows[0], Placement.at(5, 5)))
      rig.show_popup(0, 2)
      rig.mock.wait_until("the menu") { menu.configured? }
      rig.open(Role::Subsurface.new(menu, 4, 4), {40, 20})
      rig.mock.settle
      surface = rig.mock.requests.select(&.name.==("wl_subcompositor.get_subsurface")).last.args[1]
      rig.pointer(0, 1, surface, 3.0, 3.0)
      rig.pointer(3, 7, 0, LEFT, 1)
      rig.pointer(5)
      rig.wait_events(2)
      rig.kinds.should eq(%w[PointerEntered ButtonPressed])
      menu.closed?.should be_false
    end
  end

  it "hides and shows without a new role" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      wait_attached(rig, rig.surface)
      child = rig.open(Role::Subsurface.new(rig.windows[0]))
      created = subsurface(rig)
      surface = created.args[1]
      wait_attached(rig, surface)
      child.hide.should be_true
      rig.mock.settle
      attaches(rig, surface, buffer: false).should eq(1)
      drawn = attaches(rig, surface, buffer: true)
      child.show.should be_true
      rig.mock.wait_until("a new frame") { attaches(rig, surface, buffer: true) > drawn }
      subsurface(rig).id.should eq(created.id)
      subsurface(rig).args.should eq(created.args)
    end
  end

  it "restacks among its parent and siblings only" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      parent = rig.windows[0]
      first = rig.open(Role::Subsurface.new(parent))
      sibling = subsurface(rig).args[1]
      second = rig.open(Role::Subsurface.new(parent))
      child = subsurface(rig).args[0]
      nested = rig.open(Role::Subsurface.new(second))
      rig.mock.settle
      before = commits(rig, rig.surface)
      second.place_below(first).should be_true
      rig.mock.wait_until("the parent commit") { commits(rig, rig.surface) > before }
      below = rig.mock.requests.select(&.name.==("wl_subsurface.place_below")).last
      {below.id, below.args}.should eq({child, [sibling]})
      second.place_above(parent).should be_true
      rig.mock.settle
      above = rig.mock.requests.select(&.name.==("wl_subsurface.place_above")).last
      {above.id, above.args}.should eq({child, [rig.surface]})
      {second.place_above(second), second.place_above(nested), parent.place_above(first)}.should eq({false, false, false})
    end
  end

  it "keeps a new size unacknowledged while its frame awaits presenting" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      parent = rig.windows[0]
      first = rig.open(Role::Subsurface.new(parent))
      second = rig.open(Role::Subsurface.new(parent))
      rig.mock.settle
      acks = -> { rig.mock.names.count("xdg_surface.ack_configure") }
      asked = 0
      parent.on_redraw { asked += 1 }
      before = acks.call
      rig.mock.send(rig.created("xdg_surface.get_toplevel"), 0, [500_u32, 400_u32, 0_u32])
      rig.mock.send(rig.created("xdg_wm_base.get_xdg_surface"), 0, [9_u32])
      rig.mock.wait_until("the redraw request") { asked > 0 }

      committed = commits(rig, rig.surface)
      second.place_below(first)
      rig.mock.wait_until("the parent commit") { commits(rig, rig.surface) > committed }
      acks.call.should eq(before)

      parent.present { |_| }.should be_true
      rig.mock.wait_until("the acknowledgement") { acks.call > before }
    end
  end

  it "shows its frames with the parent's when synchronized" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      wait_attached(rig, rig.surface)
      child = rig.open(Role::Subsurface.new(rig.windows[0], sync: true))
      created = subsurface(rig)
      surface = created.args[1]
      wait_attached(rig, surface)
      rig.mock.settle
      rig.mock.requests.any? { |request| request.name == "wl_subsurface.set_desync" && request.id == created.args[0] }.should be_false
      parent_last = -> do
        order = rig.mock.requests.select(&.name.==("wl_surface.commit")).map(&.id)
        order.rindex!(rig.surface) > order.rindex!(surface)
      end
      parent_last.call.should be_true
      before = commits(rig, surface)
      child.hide.should be_true
      rig.mock.wait_until("the hide") { commits(rig, surface) > before }
      rig.mock.settle
      parent_last.call.should be_true
    end
  end

  it "changes between synchronized and independent frames" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      child = rig.open(Role::Subsurface.new(rig.windows[0]))
      id = subsurface(rig).args[0]
      child.sync?.should be_false
      child.sync = true
      child.sync = true
      rig.mock.wait("wl_subsurface.set_sync").id.should eq(id)
      child.sync?.should be_true
      child.synced?.should be_true
      child.sync = false
      rig.mock.wait("wl_subsurface.set_desync", 2).id.should eq(id)
      rig.mock.names.count("wl_subsurface.set_sync").should eq(1)
      rig.windows[0].sync = true
      rig.windows[0].sync?.should be_false
    end
  end

  it "places popups relative to itself" do
    with_rig(POINTER, SUBS) do |rig|
      rig.show
      child = rig.open(Role::Subsurface.new(rig.windows[0], 30, 40))
      popup = rig.open(Role::Popup.tooltip(child, Placement.at(5, 6)))
      rig.mock.wait("xdg_surface.get_popup")
      popup.position.should eq({0, 0})
      rig.mock.send(rig.created("xdg_surface.get_popup"), 0, [25_u32, 46_u32, 200_u32, 100_u32])
      rig.mock.send(rig.created("xdg_wm_base.get_xdg_surface", 2), 0, [2_u32])
      rig.mock.wait_until("the position") { popup.position == {-5, 6} }
    end
  end

  it "raises without the subcompositor" do
    with_rig(POINTER) do |rig|
      expect_raises(WindowUtil::Window::MissingProtocol, "wl_subcompositor") { rig.open(Role::Subsurface.new(rig.windows[0])) }
    end
  end
end

describe WindowUtil::Window::Lock do
  it "covers every output, and commits only after the configure" do
    with_rig(POINTER, LOCKING) do |rig|
      windows = [] of WindowUtil::Window
      lock = rig.app.lock(Style.new) { |window, _| windows << window }
      request = rig.mock.wait(LOCK_SURFACE)
      request.args[2].should eq(rig.mock.object("wl_output"))
      rig.mock.settle
      commits(rig, request.args[1]).should eq(0)
      rig.mock.send(request.args[0], 0, [3_u32, 1280_u32, 800_u32])
      wait_attached(rig, request.args[1])
      last(rig, "ext_session_lock_surface_v1.ack_configure").should eq([3])
      windows.map { |window| {window.width, window.height} }.should eq([{1280, 800}])
      lock.locked?.should be_false
    end
  end

  it "unlocks once the compositor confirmed the lock" do
    with_rig(POINTER, LOCKING) do |rig|
      locked = false
      lock = rig.app.lock(Style.new) { }
      lock.on_lock { locked = true }
      id = rig.created("ext_session_lock_manager_v1.lock")
      lock.unlock
      rig.mock.settle
      rig.mock.names.should_not contain("ext_session_lock_v1.unlock_and_destroy")
      rig.mock.send(id, 0)
      rig.mock.wait("ext_session_lock_v1.unlock_and_destroy")
      lock.finished?.should be_true
      rig.mock.names.should_not contain("ext_session_lock_v1.destroy")
    end
  end

  it "ends without unlocking when the compositor refuses" do
    with_rig(POINTER, LOCKING) do |rig|
      finished = 0
      lock = rig.app.lock(Style.new) { }
      lock.on_finish { finished += 1 }
      rig.mock.send(rig.created("ext_session_lock_manager_v1.lock"), 1)
      rig.mock.wait("ext_session_lock_v1.destroy")
      finished.should eq(1)
      lock.locked?.should be_false
      rig.mock.names.should_not contain("ext_session_lock_v1.unlock_and_destroy")
    end
  end

  it "follows outputs that come and go" do
    with_rig(POINTER, LOCKING) do |rig|
      windows = [] of WindowUtil::Window
      rig.app.lock(Style.new) { |window, _| windows << window }
      rig.mock.wait(LOCK_SURFACE)
      rig.mock.announce(90_u32, "wl_output", 4_u32)
      rig.mock.wait(LOCK_SURFACE, 2)
      windows.size.should eq(2)
      rig.mock.withdraw(90_u32)
      rig.mock.wait("ext_session_lock_surface_v1.destroy")
      windows.map(&.closed?).should eq([false, true])
    end
  end

  it "opens windows only on the chosen outputs without a block" do
    with_rig(POINTER, LOCKING) do |rig|
      rig.app.can_lock?.should be_true
      lock = rig.app.lock
      id = rig.created("ext_session_lock_manager_v1.lock")
      rig.mock.send(id, 0)
      rig.mock.wait_until("the lock") { lock.locked? }
      output_id = rig.mock.object("wl_output")
      rig.mock.announce(90_u32, "wl_output", 4_u32)
      rig.mock.wait_until("the output") { rig.app.outputs.size == 2 }
      rig.mock.settle
      rig.mock.names.should_not contain(LOCK_SURFACE)

      first, second = rig.app.outputs
      window = lock.cover(first)
      rig.mock.wait(LOCK_SURFACE).args[2].should eq(output_id)
      expect_raises(WindowUtil::Wayland::Error, "already has a lock window") { lock.cover(first) }
      window.close
      lock.cover(first).closed?.should be_false

      rig.mock.withdraw(90_u32)
      rig.mock.wait_until("the output to go") { !second.connected? }
      expect_raises(WindowUtil::Wayland::Error, "output is disconnected") { lock.cover(second) }
      lock.unlock
      expect_raises(WindowUtil::Wayland::Error, "session lock is over") { lock.cover(first) }
    end
  end

  it "leaves a window open that refuses to close" do
    with_rig(POINTER, LOCKING) do |rig|
      windows = [] of WindowUtil::Window
      dismissed = [0, 0]
      lock = rig.app.lock(Style.new) do |window, _|
        index = windows.size
        windows << window
        window.on_event { |event| dismissed[index] += 1 if event.is_a?(WindowUtil::Window::Event::Dismissed) }
        window.on_close { false }
      end
      rig.mock.announce(90_u32, "wl_output", 4_u32)
      rig.mock.wait(LOCK_SURFACE, 2)
      rig.mock.withdraw(90_u32)
      rig.mock.wait_until("the unplugged window's event") { dismissed == [0, 1] }
      rig.mock.send(rig.created("ext_session_lock_manager_v1.lock"), 1)
      rig.mock.wait_until("the end of the lock") { lock.finished? }
      dismissed.should eq([1, 1])
      windows.map(&.closed?).should eq([false, false])
      windows.each(&.close)
    end
  end

  it "stays locked when the app closes without unlocking" do
    names = [] of String
    with_rig(POINTER, LOCKING) do |rig|
      lock = rig.app.lock(Style.new) { }
      rig.mock.send(rig.created("ext_session_lock_manager_v1.lock"), 0)
      rig.mock.wait_until("the lock") { lock.locked? }
      rig.app.close
      rig.mock.settle
      names = rig.mock.names
    end
    names.should_not contain("ext_session_lock_v1.unlock_and_destroy")
  end

  it "unlocks when the confirmation comes after the app starts to close" do
    names = [] of String
    with_rig(POINTER, LOCKING) do |rig|
      lock = rig.app.lock(Style.new) { }
      id = rig.created("ext_session_lock_manager_v1.lock")
      lock.unlock
      spawn do
        sleep 100.milliseconds
        rig.mock.send(id, 0)
      end
      rig.app.close
      rig.mock.settle
      names = rig.mock.names
    end
    names.should contain("ext_session_lock_v1.unlock_and_destroy")
  end

  it "unlocks when a handler unlocks and closes the app" do
    names = [] of String
    with_rig(POINTER, LOCKING) do |rig|
      lock = rig.app.lock(Style.new) { }
      lock.on_lock do
        lock.unlock
        rig.app.close
      end
      rig.mock.send(rig.created("ext_session_lock_manager_v1.lock"), 0)
      rig.mock.wait_until("the close") { rig.app.closed? }
      rig.mock.settle
      names = rig.mock.names
    end
    names.count("ext_session_lock_v1.unlock_and_destroy").should eq(1)
  end

  it "stays locked when a handler closes the app without unlocking" do
    names = [] of String
    with_rig(POINTER, LOCKING) do |rig|
      lock = rig.app.lock(Style.new) { }
      lock.on_lock { rig.app.close }
      rig.mock.send(rig.created("ext_session_lock_manager_v1.lock"), 0)
      rig.mock.wait_until("the close") { rig.app.closed? }
      rig.mock.settle
      names = rig.mock.names
    end
    names.should_not contain("ext_session_lock_v1.unlock_and_destroy")
  end

  it "closes once when two fibers close the app" do
    names = [] of String
    with_rig(POINTER, LOCKING) do |rig|
      lock = rig.app.lock(Style.new) { }
      id = rig.created("ext_session_lock_manager_v1.lock")
      lock.unlock
      first = Channel(Nil).new(1)
      spawn do
        rig.app.close
        first.send(nil)
      end
      Fiber.yield
      expect_raises(WindowUtil::Wayland::Error, "app is closed") { rig.app.window }
      spawn do
        sleep 50.milliseconds
        rig.mock.send(id, 0)
      end
      rig.app.close
      rig.app.closed?.should be_true
      first.receive
      rig.mock.settle
      names = rig.mock.names
    end
    names.count("ext_session_lock_v1.unlock_and_destroy").should eq(1)
  end

  it "allows one lock and no popups on it" do
    with_rig(POINTER, LOCKING) do |rig|
      windows = [] of WindowUtil::Window
      rig.app.lock(Style.new) { |window, _| windows << window }
      expect_raises(WindowUtil::Wayland::Error) { rig.app.lock(Style.new) { } }
      expect_raises(WindowUtil::Window::InvalidParent, "a popup cannot open from a lock screen") do
        rig.open(Role::Popup.tooltip(windows[0], Placement.at(1, 1)))
      end
    end
    with_rig(POINTER) do |rig|
      rig.app.can_lock?.should be_false
      expect_raises(WindowUtil::Window::MissingProtocol, "ext_session_lock_manager_v1") { rig.app.lock(Style.new) { } }
    end
  end
end

describe WindowUtil::Window::Output do
  it "shows a window fullscreen on the chosen output" do
    with_rig(POINTER, LAYERS) do |rig|
      window = rig.windows[0]
      window.fullscreen = rig.app.outputs.first
      rig.mock.wait("xdg_toplevel.set_fullscreen").args[0].should eq(rig.mock.object("wl_output"))
      window.fullscreen = true
      rig.mock.wait("xdg_toplevel.set_fullscreen", 2).args[0].should eq(0)
      window.fullscreen = false
      rig.mock.wait("xdg_toplevel.unset_fullscreen")
    end
  end

  it "refuses fullscreen on a disconnected output" do
    with_rig(POINTER, LAYERS) do |rig|
      output = rig.app.outputs.first
      rig.mock.withdraw(output.global)
      rig.mock.wait_until("the output to go") { !output.connected? }
      expect_raises(WindowUtil::Wayland::Error, "output is disconnected") { rig.windows[0].fullscreen = output }
      rig.mock.names.should_not contain("xdg_toplevel.set_fullscreen")
    end
  end

  it "reports what the compositor says about it" do
    with_rig(POINTER, LAYERS) do |rig|
      output = rig.app.outputs.first
      id = rig.mock.object("wl_output")
      rig.mock.send(id, 0, [1920_u32, (-200).to_u32!, 600_u32, 340_u32, 0_u32] + string("ACME") + string("Wide 27") + [0_u32])
      rig.mock.send(id, 1, [1_u32, 2560_u32, 1440_u32, 143856_u32])
      rig.mock.send(id, 1, [0_u32, 800_u32, 600_u32, 60000_u32])
      rig.mock.send(id, 3, [2_u32])
      rig.mock.send(id, 4, string("DP-1"))
      rig.mock.send(id, 5, string("A screen"))
      rig.mock.send(id, 2)
      rig.mock.wait_until("the description") { output.description == "A screen" }
      {output.name, output.width, output.height, output.scale}.should eq({"DP-1", 2560, 1440, 2})
      {output.x, output.y, output.refresh_rate}.should eq({1920, -200, 143.856})
      {output.make, output.model}.should eq({"ACME", "Wide 27"})
    end
  end

  it "takes the logical position and size from the compositor" do
    with_rig(POINTER, LAYERS.merge({"zxdg_output_manager_v1" => 3_u32})) do |rig|
      output = rig.app.outputs.first
      id = rig.mock.object("wl_output")
      logical = rig.created("zxdg_output_manager_v1.get_xdg_output")
      rig.mock.send(id, 1, [1_u32, 2560_u32, 1440_u32, 60000_u32])
      rig.mock.send(logical, 0, [100_u32, 50_u32])
      rig.mock.send(logical, 1, [3200_u32, 1800_u32])
      rig.mock.send(id, 0, [7_u32, 8_u32, 600_u32, 340_u32, 0_u32] + string("ACME") + string("Wide 27") + [0_u32])
      rig.mock.wait_until("the geometry") { output.make == "ACME" }
      {output.x, output.y}.should eq({100, 50})
      output.logical_size.should eq({3200, 1800})
      {output.width, output.height}.should eq({2560, 1440})
      rig.mock.withdraw(output.global)
      rig.mock.wait("zxdg_output_v1.destroy")
    end
  end

  it "derives the logical size from the scale otherwise" do
    with_rig(POINTER, LAYERS) do |rig|
      output = rig.app.outputs.first
      id = rig.mock.object("wl_output")
      rig.mock.send(id, 1, [1_u32, 2560_u32, 1440_u32, 60000_u32])
      rig.mock.send(id, 3, [2_u32])
      rig.mock.wait_until("the scale") { output.scale == 2 }
      output.logical_size.should eq({1280, 720})
    end
  end

  it "comes and goes with its global" do
    with_rig(POINTER, LAYERS) do |rig|
      rig.mock.announce(90_u32, "wl_output", 4_u32)
      rig.mock.wait_until("the output") { rig.app.outputs.size == 2 }
      rig.mock.withdraw(90_u32)
      rig.mock.wait("wl_output.release")
      rig.app.outputs.size.should eq(1)
    end
  end
end

describe "WindowUtil::Window surroundings" do
  it "follows the outputs the window is on" do
    with_rig(POINTER, LAYERS) do |rig|
      window, app = rig.windows[0], rig.app
      changes = 0
      window.on_event { |event| changes += 1 if event.is_a?(WindowUtil::Window::Event::OutputsChanged) }
      first = rig.mock.object("wl_output")
      rig.mock.announce(90_u32, "wl_output", 4_u32)
      rig.mock.wait_until("the output") { app.outputs.size == 2 }
      second = rig.mock.object("wl_output")
      second.should_not eq(first)
      # Entering twice counts once.
      [first, first, second].each { |id| rig.mock.send(rig.surface(0), 0, [id]) }
      rig.mock.wait_until("both outputs") { window.outputs.size == 2 }
      window.outputs.should eq(app.outputs)
      rig.mock.send(rig.surface(0), 1, [first])
      rig.mock.wait_until("the leave") { window.outputs.size == 1 }
      window.outputs.first.should be(app.outputs[1])
      changes.should eq(3)
    end
  end

  it "drops an output that is unplugged" do
    with_rig(POINTER, LAYERS) do |rig|
      window = rig.windows[0]
      rig.mock.announce(90_u32, "wl_output", 4_u32)
      rig.mock.wait_until("the output") { rig.app.outputs.size == 2 }
      rig.mock.send(rig.surface(0), 0, [rig.mock.object("wl_output")])
      rig.mock.wait_until("the enter") { window.outputs.size == 1 }
      rig.mock.withdraw(90_u32)
      rig.mock.wait("wl_output.release")
      window.outputs.should be_empty
    end
  end

  it "assumes every action until the compositor lists them" do
    with_rig(POINTER, LAYERS) do |rig|
      window = rig.windows.last
      window.capabilities.should eq(WindowUtil::Window::Capabilities::All)
      seen = [] of WindowUtil::Window::Capabilities
      window.on_event { |event| seen << event.capabilities if event.is_a?(WindowUtil::Window::Event::CapabilitiesChanged) }
      # Window menu, minimize and a value from a later version.
      rig.mock.send(rig.mock.object("xdg_toplevel"), 3, [12_u32, 1_u32, 4_u32, 9_u32])
      rig.mock.settle
      seen.should be_empty
      rig.mock.configure_toplevel(300, 200, 70_u32)
      rig.mock.wait_until("the actions") { !seen.empty? }
      expected = WindowUtil::Window::Capabilities::WindowMenu | WindowUtil::Window::Capabilities::Minimize
      seen.should eq([expected])
      window.capabilities.should eq(expected)
      # The next configure without a new list keeps it.
      rig.mock.configure_toplevel(310, 200, 71_u32)
      rig.mock.wait_until("the size") { window.width == 310 }
      seen.size.should eq(1)
    end
  end

  it "offers no actions for a panel" do
    with_rig(POINTER, LAYERS) do |rig|
      panel = rig.open(Role::Layer.new(anchors: Sides::Top), {640, 30})
      show_layer(rig, 640, 30)
      panel.capabilities.should eq(WindowUtil::Window::Capabilities::None)
    end
  end
end
