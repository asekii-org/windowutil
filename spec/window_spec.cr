require "./window_helper"

private def with_effects(&)
  with_app(MockCompositor::CORE.merge(MockCompositor::SCALING).merge(MockCompositor::EFFECTS)) do |app, mock|
    yield app, mock
  end
end

describe WindowUtil::Window::Color do
  it "converts to premultiplied pixels" do
    WindowUtil::Window::Color.new(0xff8800ff).to_pixel.should eq(0xffff8800_u32)
    WindowUtil::Window::Color.new(0xffffff80).to_pixel.should eq(0x80808080_u32)
    WindowUtil::Window::Color::TRANSPARENT.to_pixel.should eq(0_u32)
  end
end

describe WindowUtil::Window::Canvas do
  it "blends, scales and clips rectangles" do
    pixels = Slice(UInt32).new(16, 0_u32)
    canvas = WindowUtil::Window::Canvas.new(pixels, 4, 4, 2.0)
    canvas.width.should eq(2.0)
    canvas.clear(WindowUtil::Window::Color.new(0x000000ff))
    canvas.fill_rect(1, 1, 10, 10, WindowUtil::Window::Color.new(0xffffff80))
    pixels[0].should eq(0xff000000_u32)
    pixels[9].should eq(0xff000000_u32)
    pixels[10].should eq(0xff808080_u32)
    pixels[15].should eq(0xff808080_u32)
  end

  it "ignores rectangles outside the canvas" do
    pixels = Slice(UInt32).new(4, 0_u32)
    canvas = WindowUtil::Window::Canvas.new(pixels, 2, 2, 1.0)
    canvas.fill_rect(-5, -5, 2, 2, WindowUtil::Window::Color.new(0xffffffff))
    canvas.fill_rect(9, 9, 2, 2, WindowUtil::Window::Color.new(0xffffffff))
    pixels.all?(&.zero?).should be_true
  end

  it "makes rounded corners transparent" do
    pixels = Slice(UInt32).new(400, 0xffffffff_u32)
    WindowUtil::Window::Canvas.new(pixels, 20, 20, 1.0).clip_corners(8)
    {0, 19, 380, 399}.each { |corner| pixels[corner].should eq(0_u32) }
    pixels[10].should eq(0xffffffff_u32)
    pixels[210].should eq(0xffffffff_u32)
  end

  it "clips each corner by its own radius" do
    pixels = Slice(UInt32).new(400, 0xffffffff_u32)
    WindowUtil::Window::Canvas.new(pixels, 20, 20, 1.0).clip_corners(WindowUtil::Window::Corners.new(8.0, 0.0, 0.0, 8.0))
    pixels[0].should eq(0_u32)
    pixels[399].should eq(0_u32)
    pixels[19].should eq(0xffffffff_u32)
    pixels[380].should eq(0xffffffff_u32)
  end
end

describe WindowUtil::Window::App do
  it "names the missing protocol" do
    mock = MockCompositor.new({"wl_compositor" => 6_u32, "wl_shm" => 1_u32})
    connection = WindowUtil::Wayland::Connection.from_socket(mock.client)
    error = expect_raises(WindowUtil::Window::MissingProtocol) { WindowUtil::Window::App.new(connection) }
    error.interface_name.should eq("xdg_wm_base")
  ensure
    connection.try(&.close)
    mock.try(&.close)
  end
end

describe WindowUtil::Window do
  it "attaches a buffer only after the first configure" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.settle
      mock.names.should_not contain("wl_surface.attach")

      mock.configure_toplevel(0, 0, 7_u32)
      mock.wait("wl_surface.commit", 2)
      mock.wait("xdg_surface.ack_configure").args.should eq([7_u32])
      mock.wait("xdg_surface.set_window_geometry").args.should eq([0_u32, 0_u32, 400_u32, 300_u32])
      names = mock.names
      names.index!("xdg_surface.ack_configure").should be < names.index!("wl_surface.attach")
      {window.width, window.height}.should eq({400, 300})
      app.stop
      finish_app(done)
    end
  end

  it "renders at the fractional scale and keeps logical geometry" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.send(mock.object("wp_fractional_scale_v1"), 0, [180_u32])
      mock.configure_toplevel(401, 300, 1_u32)
      mock.wait("wl_surface.commit", 2)
      buffer = mock.wait("wl_shm_pool.create_buffer").args
      buffer[2, 3].should eq([602_u32, 450_u32, 2408_u32])
      mock.wait("wp_viewport.set_destination").args.should eq([401_u32, 300_u32])
      window.scale.should eq(1.5)
      app.stop
      finish_app(done)
    end
  end

  it "paces redraws by frame callbacks" do
    with_app do |app, mock|
      window = app.window
      draws = 0
      window.on_draw { |_| draws += 1 }
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      3.times { window.redraw }
      mock.settle
      draws.should eq(1)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      mock.wait("wl_surface.commit", 3)
      mock.settle
      draws.should eq(2)
      app.stop
      finish_app(done)
    end
  end

  it "acknowledges an unchanged configure without drawing" do
    with_app do |app, mock|
      app.window(size: {400, 300})
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(400, 300, 1_u32)
      mock.wait("wl_surface.commit", 2)
      mock.configure_toplevel(400, 300, 2_u32)
      mock.wait("wl_surface.commit", 3)
      mock.wait("xdg_surface.ack_configure", 2).args.should eq([2_u32])
      mock.names.count("wl_surface.attach").should eq(1)
      app.stop
      finish_app(done)
    end
  end

  it "reports size and state changes" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      events = [] of WindowUtil::Window::Event::Any
      window.on_event { |event| events << event }
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(800, 600, 1_u32, [1_u32, 4_u32])
      mock.wait("wl_surface.commit", 2)
      states = WindowUtil::Window::States::Maximized | WindowUtil::Window::States::Activated
      window.states.should eq(states)
      events.should contain(WindowUtil::Window::Event::Resized.new(800, 600))
      events.should contain(WindowUtil::Window::Event::StatesChanged.new(states))
      app.stop
      finish_app(done)
    end
  end

  it "leaves the buffer to an external renderer" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      sizes = [] of {Int32, Int32}
      window.on_render { |frame| sizes << {frame.pixel_width, frame.pixel_height} }
      window.surface_ptr.null?.should be_false
      app.display_ptr.null?.should be_false
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      sizes.should eq([{400, 300}])
      mock.wait("xdg_surface.ack_configure")
      mock.names.should_not contain("wl_surface.attach")
      app.stop
      finish_app(done)
    end
  end

  it "waits for a frame to be presented from outside" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      needed = 0
      window.on_redraw { needed += 1 }
      window.configured?.should be_false
      window.present { |_| }.should be_false
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(500, 350, 1_u32)
      mock.wait_until("the redraw request") { needed == 1 }
      mock.settle
      needed.should eq(1)
      window.configured?.should be_true
      mock.names.should_not contain("xdg_surface.ack_configure")
      sizes = [] of {Int32, Int32}
      window.present { |frame| sizes << {frame.pixel_width, frame.pixel_height} }.should be_true
      mock.wait("wl_surface.commit", 2)
      sizes.should eq([{500, 350}])
      names = mock.names
      names.count("xdg_surface.ack_configure").should eq(1)
      names.index!("xdg_surface.ack_configure").should be < names.rindex!("wl_surface.commit")
      app.stop
      finish_app(done)
    end
  end

  it "shows a buffer of the caller and leaves its release to them" do
    with_app do |app, mock|
      released = 0
      pool_fd = LibC.memfd_create("spec", 1_u32)
      LibC.ftruncate(pool_fd, 400 * 300 * 4)
      pool = app.shm.create_pool(pool_fd, 400 * 300 * 4, WindowUtil::Wayland::NoopData.new)
      format = WindowUtil::Wayland::Protocol::WlShm::Format::Argb8888
      buffer = pool.create_buffer(0, 400, 300, 1600, format, app.handle) do |_, _, event|
        released += 1 if event.is_a?(WindowUtil::Wayland::Protocol::WlBuffer::Event::Release)
      end
      LibC.close(pool_fd)
      window = app.window(size: {400, 300})
      window.on_redraw { }
      window.present(buffer).should be_false

      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait_until("the configure") { window.configured? }
      window.present(buffer).should be_true
      attached = mock.wait("wl_surface.attach").args[0]
      attached.should eq(mock.wait("wl_shm_pool.create_buffer").args[0])
      mock.wait("wl_surface.commit", 2)
      mock.send(attached, 0, [] of UInt32)
      mock.wait_until("the release") { released == 1 }
      app.stop
      finish_app(done)
    end
  end

  it "still owes a frame whose drawing failed" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      needed = 0
      window.on_redraw { needed += 1 }
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait_until("the redraw request") { needed == 1 }
      expect_raises(Exception, "no context") { window.present { |_| raise "no context" } }
      window.present { |_| }.should be_true
      mock.wait("wl_surface.commit", 2)
      mock.wait("xdg_surface.ack_configure")
      app.stop
      finish_app(done)
    end
  end

  it "reports when a frame was shown" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      shown = [] of UInt32
      window.on_event { |event| shown << event.time if event.is_a?(WindowUtil::Window::Event::FrameShown) }
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      callback = mock.wait("wl_surface.frame").args[0]
      mock.wait("wl_surface.commit", 2)
      mock.send(callback, 0, [1234_u32])
      mock.wait_until("the frame event") { !shown.empty? }
      shown.should eq([1234_u32])
      app.stop
      finish_app(done)
    end
  end

  it "knows the largest size the compositor suggests" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      window.bounds.should be_nil
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.send(mock.object("xdg_toplevel"), 2, [800_u32, 600_u32])
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("xdg_surface.ack_configure")
      window.bounds.should eq({800, 600})
      app.stop
      finish_app(done)
    end
  end

  it "surrounds the content with shadow tiles that ignore input" do
    with_effects do |app, mock|
      app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      content = mock.wait("wl_compositor.create_surface").args[0]
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.frame")
      mock.wait_until("the content commit") { mock.requests.count { |r| r.id == content && r.name == "wl_surface.commit" } == 2 }

      tiles = tile_surfaces(mock)
      tiles.size.should eq(8)
      mapped_tiles(mock).all?.should be_true
      positions = tile_positions(mock)
      positions.should contain({-24, -18})
      positions.should contain({364, 270})

      below = mock.requests.select(&.name.==("wl_subsurface.place_below"))
      below.map(&.args[0]).should eq([content] * 8)
      regions = mock.requests.select { |r| tiles.includes?(r.id) && r.name == "wl_surface.set_input_region" }
      regions.size.should eq(8)
      regions.none?(&.args[0].zero?).should be_true
      mock.names.should_not contain("wl_region.add")

      commits = mock.requests.select(&.name.==("wl_surface.commit")).map(&.id)
      commits.last.should eq(content)
      commits[1..-2].sort.should eq(tiles.sort)
      app.stop
      finish_app(done)
    end
  end

  it "keeps shadow tiles on whole pixels at fractional scales" do
    with_effects do |app, mock|
      app.window(size: {403, 297}, style: WindowUtil::Window::Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.send(mock.object("wp_fractional_scale_v1"), 0, [96_u32])
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait_until("the shadow") { mapped_tiles(mock).count(true) == 8 }

      # At a scale of 0.8, five logical units are four pixels.
      tile_positions(mock).each { |x, y| {x % 5, y % 5}.should eq({0, 0}) }
      content = mock.requests.find! { |r| r.name == "wp_viewport.set_destination" }.id
      sizes = mock.requests.select { |r| r.name == "wp_viewport.set_destination" && r.id != content }
      sizes.size.should be >= 8
      sizes.each { |size| size.args.map(&.% 5).should eq([0, 0]) }
      app.stop
      finish_app(done)
    end
  end

  it "drops the shadow while maximized and restores it" do
    with_effects do |app, mock|
      app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait_until("the shadow") { mapped_tiles(mock).count(true) == 8 }
      mock.configure_toplevel(800, 600, 2_u32, [1_u32])
      mock.wait_until("the shadow to go") { mapped_tiles(mock).none? }
      mock.configure_toplevel(400, 300, 3_u32)
      mock.wait_until("the shadow to return") { mapped_tiles(mock).count(true) == 8 }
      app.stop
      finish_app(done)
    end
  end

  it "keeps the shadow off tiled edges" do
    with_effects do |app, mock|
      app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(400, 300, 1_u32, [5_u32])
      mock.wait_until("the shadow") { mapped_tiles(mock).any? }
      mock.settle
      tile_positions(mock).none? { |x, _| x < 0 }.should be_true
      tile_positions(mock).any? { |_, y| y < 0 }.should be_true
      app.stop
      finish_app(done)
    end
  end

  it "never gives a shadow tile an empty size" do
    with_effects do |app, mock|
      app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(10, 10, 1_u32)
      mock.wait_until("the shadow") { mapped_tiles(mock).any? }
      mock.settle
      mock.requests.select(&.name.==("wp_viewport.set_destination")).each do |request|
        request.args.all? { |size| size.unsafe_as(Int32) > 0 }.should be_true
      end
      app.stop
      finish_app(done)
    end
  end

  it "goes without shadow and blur when the compositor lacks them" do
    with_app do |app, mock|
      app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(shadow: WindowUtil::Window::Shadow.new, blur: true))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      app.stop
      finish_app(done)
    end
  end

  it "blurs its shape while the compositor offers blur" do
    with_effects do |app, mock|
      app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(radius: 12, blur: true))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      manager = mock.object("ext_background_effect_manager_v1")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      mock.names.should_not contain("ext_background_effect_surface_v1.set_blur_region")

      mock.send(manager, 0, [1_u32])
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      mock.wait("ext_background_effect_surface_v1.set_blur_region").args[0].should_not eq(0_u32)
      rows = mock.requests.select(&.name.==("wl_region.add")).map(&.args)
      rows.sum(&.[3]).should eq(300)
      rows.max_of(&.[2]).should eq(400)
      rows.min_of(&.[2]).should be < 400

      mock.send(manager, 0, [0_u32])
      mock.send(mock.wait("wl_surface.frame", 2).args[0], 0, [0_u32])
      mock.wait("ext_background_effect_surface_v1.set_blur_region", 2).args[0].should eq(0_u32)
      app.stop
      finish_app(done)
    end
  end

  it "blurs through KDE's protocol when the newer one is missing" do
    globals = MockCompositor::CORE.merge(MockCompositor::SCALING).merge({"org_kde_kwin_blur_manager" => 1_u32})
    with_app(globals) do |app, mock|
      window = app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(radius: 12, blur: true))
      window.on_draw { }
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      names = mock.names
      (names.index!("org_kde_kwin_blur.set_region") < names.index!("org_kde_kwin_blur.commit")).should be_true
      (names.index!("org_kde_kwin_blur.commit") < names.rindex!("wl_surface.commit")).should be_true
      rows = mock.requests.select { |request| request.name == "wl_region.add" }
      rows.sum(&.args[3]).should eq(300)

      mock.configure_toplevel(500, 200, 2_u32)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      mock.wait("org_kde_kwin_blur_manager.create", 2)
      mock.wait("org_kde_kwin_blur.release")
      app.stop
      finish_app(done)
    end
  end

  it "prefers the newer blur protocol" do
    globals = MockCompositor::CORE.merge(MockCompositor::EFFECTS).merge({"org_kde_kwin_blur_manager" => 1_u32})
    with_app(globals) do |app, _|
      app.kde_blur.should be_nil
      app.background_effects.should_not be_nil
    end
  end

  it "destroys effects before the surface" do
    with_effects do |app, mock|
      window = app.window(size: {400, 300}, style: WindowUtil::Window::Style.new(radius: 12, shadow: WindowUtil::Window::Shadow.new, blur: true))
      done = run_app(app)
      mock.wait("wl_surface.commit")
      content = mock.wait("wl_compositor.create_surface").args[0]
      mock.send(mock.object("ext_background_effect_manager_v1"), 0, [1_u32])
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("ext_background_effect_surface_v1.set_blur_region")
      window.close
      finish_app(done)
      mock.wait_until("the surface to go") { mock.requests.any? { |r| r.id == content && r.name == "wl_surface.destroy" } }
      mock.settle
      names = mock.requests.take_while { |r| !(r.id == content && r.name == "wl_surface.destroy") }.map(&.name)
      names.count("wl_subsurface.destroy").should eq(8)
      names.count("wl_surface.destroy").should eq(8)
      names.should contain("ext_background_effect_surface_v1.destroy")
      app.stop
    end
  end

  it "hands the title bar to the compositor and back" do
    with_app(MockCompositor::CORE.merge(MockCompositor::SCALING).merge({"zxdg_decoration_manager_v1" => 1_u32})) do |app, mock|
      window = app.window
      changes = [] of Bool
      window.on_event { |event| changes << event.decorated if event.is_a?(WindowUtil::Window::Event::DecorationChanged) }
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.attach")
      window.decorated?.should be_false

      window.decorated = true
      mock.wait("zxdg_toplevel_decoration_v1.set_mode", 2).args.should eq([2_u32])
      decoration = mock.wait("zxdg_toplevel_decoration_v1.set_mode").id
      mock.send(decoration, 0, [2_u32])
      mock.settle
      window.decorated?.should be_false
      mock.configure_toplevel(0, 0, 2_u32)
      mock.wait_until("the title bar") { window.decorated? }

      window.decorated = false
      mock.wait("zxdg_toplevel_decoration_v1.set_mode", 3).args.should eq([1_u32])
      mock.send(decoration, 0, [1_u32])
      mock.configure_toplevel(0, 0, 3_u32)
      mock.wait_until("the title bar to go") { changes.size == 2 }
      changes.should eq([true, false])
      app.stop
    end
  end

  it "asks before closing and tears objects down in order" do
    with_app(MockCompositor::CORE.merge(MockCompositor::SCALING).merge({"zxdg_decoration_manager_v1" => 1_u32})) do |app, mock|
      window = app.window
      allow = false
      asked = 0
      window.on_close { asked += 1; allow }
      done = run_app(app)
      mock.wait("zxdg_toplevel_decoration_v1.set_mode").args.should eq([1_u32])
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)

      toplevel = mock.object("xdg_toplevel")
      mock.send(toplevel, 1)
      mock.wait_until("the close request") { asked == 1 }
      window.closed?.should be_false

      allow = true
      mock.send(toplevel, 1)
      finish_app(done)
      window.closed?.should be_true
      app.windows.should be_empty
      mock.wait("wl_buffer.destroy")
      mock.names.select(&.ends_with?(".destroy")).last(7).should eq(%w[
        wp_fractional_scale_v1.destroy wp_viewport.destroy zxdg_toplevel_decoration_v1.destroy
        xdg_toplevel.destroy xdg_surface.destroy wl_surface.destroy wl_buffer.destroy
      ])
    end
  end

  it "ends the loop with an error when the compositor disconnects" do
    with_app do |app, mock|
      app.window
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.close
      expect_raises(WindowUtil::Wayland::Error) { finish_app(done) }
    end
  end
end
