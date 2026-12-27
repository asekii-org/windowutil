require "./input_rig"

private ICONS   = MockCompositor::INPUT.merge({"xdg_toplevel_icon_manager_v1" => 1_u32})
private MANAGER = "xdg_toplevel_icon_manager_v1"

private def text(args : Array(UInt32)) : String
  String.new(args[1..].to_unsafe.as(UInt8*).to_slice(args[0].to_i - 1))
end

private def scales(rig) : Array(UInt32)
  rig.mock.requests.select { |request| request.name == "xdg_toplevel_icon_v1.add_buffer" }.map(&.args[1])
end

private def drawn_icon(sizes = [] of Float64) : WindowUtil::Window::Icon
  WindowUtil::Window::Icon.new(64) do |canvas|
    sizes << canvas.width
    canvas.fill_rect(0, 0, 64, 64, WindowUtil::Window::Color.new(0xff0000ff_u32))
  end
end

describe WindowUtil::Window::Icon do
  it "refuses an empty drawing" do
    expect_raises(ArgumentError, "icon size") { WindowUtil::Window::Icon.new(0) { } }
  end

  it "sets a themed icon and commits it" do
    with_rig(POINTER, ICONS) do |rig|
      rig.windows[0].on_draw { }
      rig.show
      rig.mock.wait("wl_surface.attach")
      rig.mock.settle
      commits = rig.mock.requests.count { |request| request.name == "wl_surface.commit" }
      rig.windows[0].icon = WindowUtil::Window::Icon.new("text-editor")
      text(rig.mock.wait("xdg_toplevel_icon_v1.set_name").args).should eq("text-editor")
      icon = rig.mock.wait("#{MANAGER}.create_icon").args[0]
      rig.mock.wait("#{MANAGER}.set_icon").args[1].should eq(icon)
      rig.mock.wait("wl_surface.commit", commits + 1)
      scales(rig).should be_empty
    end
  end

  it "resets the icon with nil" do
    with_rig(POINTER, ICONS) do |rig|
      rig.windows[0].icon = nil
      rig.mock.wait("#{MANAGER}.set_icon").args[1].should eq(0)
    end
  end

  it "destroys the icon before its buffers" do
    with_rig(POINTER, ICONS) do |rig|
      sizes = [] of Float64
      rig.windows[0].icon = drawn_icon(sizes)
      rig.mock.wait("xdg_toplevel_icon_v1.destroy")
      rig.mock.settle
      names = rig.mock.requests.map(&.name)
      set = names.index!("#{MANAGER}.set_icon")
      destroyed = names.index!("xdg_toplevel_icon_v1.destroy")
      (set < destroyed).should be_true
      buffers = rig.mock.requests.select { |request| request.name == "xdg_toplevel_icon_v1.add_buffer" }.map(&.args[0])
      buffers.size.should eq(10)
      rig.mock.requests.each_with_index do |request, index|
        next unless request.name == "wl_buffer.destroy" && buffers.includes?(request.id)
        (index > destroyed).should be_true
      end
      sizes.uniq.should eq([64.0])
    end
  end

  it "draws again when the compositor names other sizes" do
    with_rig(POINTER, ICONS) do |rig|
      rig.windows[0].icon = drawn_icon
      rig.mock.wait("#{MANAGER}.set_icon")
      rig.device(MANAGER, 0, 24_u32)
      rig.device(MANAGER, 1)
      rig.mock.wait("#{MANAGER}.set_icon", 2)
      scales(rig).should eq([1, 2] * 5 + [1, 2])
      rig.device(MANAGER, 0, 24_u32)
      rig.device(MANAGER, 1)
      rig.mock.settle
      rig.mock.requests.count { |request| request.name == "#{MANAGER}.set_icon" }.should eq(2)
    end
  end

  it "frees the icon when the drawing raises" do
    with_rig(POINTER, ICONS) do |rig|
      expect_raises(Exception, "boom") { rig.windows[0].icon = WindowUtil::Window::Icon.new(64) { raise "boom" } }
      rig.windows[0].icon.should be_nil
      rig.app.wake
      rig.mock.wait("xdg_toplevel_icon_v1.destroy")
      rig.mock.settle
      rig.mock.requests.none? { |request| request.name == "#{MANAGER}.set_icon" }.should be_true
    end
  end

  it "is ignored without the protocol" do
    with_rig(POINTER, MockCompositor::INPUT) do |rig|
      icon = drawn_icon
      rig.windows[0].icon = icon
      rig.windows[0].icon.should be(icon)
    end
  end
end
