require "./window_helper"

private alias Rect = WindowUtil::Window::Rect
private alias Region = WindowUtil::Window::Region
private alias Canvas = WindowUtil::Window::Canvas
private alias Color = WindowUtil::Window::Color

private def paint_mask(mask : Array(Int32), side : Int32, rects : Enumerable(Rect)) : Nil
  rects.each do |rect|
    (rect.y...rect.bottom).each do |y|
      (rect.x...rect.right).each { |x| mask[y * side + x] += 1 }
    end
  end
end

private def random_rect(random : Random, side : Int32, most : Int32) : Rect
  x = random.rand(side - 1)
  y = random.rand(side - 1)
  Rect.new(x, y, random.rand(1..{most, side - x}.min), random.rand(1..{most, side - y}.min))
end

private record Box, x : Int32, y : Int32, width : Int32, height : Int32, color : Color

private def random_box(random : Random) : Box
  Box.new(random.rand(-10..150), random.rand(-10..110), random.rand(1..60), random.rand(1..40),
    Color.new(random.rand(UInt32)))
end

private def paint(canvas : Canvas, scene : Array(Box)) : Nil
  scene.each { |box| canvas.fill_rect(box.x, box.y, box.width, box.height, box.color) }
end

private def damage_requests(mock) : Array(Array(Int32))
  mock.requests.select { |request| request.name == "wl_surface.damage_buffer" }
    .map { |request| request.args.map(&.unsafe_as(Int32)) }
end

describe WindowUtil::Window::Region do
  it "covers exactly what was added, without overlaps, below the limit" do
    random = Random.new(1)
    200.times do
      region = Region.new
      expected = Array.new(40 * 40, 0)
      4.times do
        rect = random_rect(random, 40, 20)
        region.add(rect)
        paint_mask(expected, 40, [rect])
        break if region.rects.size >= Region::LIMIT
      end
      next if region.rects.size >= Region::LIMIT
      actual = Array.new(40 * 40, 0)
      paint_mask(actual, 40, region.rects)
      actual.should eq(expected.map { |count| count > 0 ? 1 : 0 })
    end
  end

  it "stays disjoint and within the limit when many rectangles are added" do
    random = Random.new(2)
    100.times do
      region = Region.new
      expected = Array.new(60 * 60, 0)
      40.times do
        rect = random_rect(random, 60, 8)
        region.add(rect)
        paint_mask(expected, 60, [rect])
        region.rects.size.should be <= Region::LIMIT
      end
      actual = Array.new(60 * 60, 0)
      paint_mask(actual, 60, region.rects)
      actual.max.should eq(1)
      expected.each_with_index { |count, index| actual[index].should eq(1) if count > 0 }
    end
  end

  it "subtracts another region" do
    random = Random.new(3)
    100.times do
      region = Region.full(40, 40)
      hole = Region.new
      5.times { hole.add(random_rect(random, 40, 15)) }
      region.subtract(hole)
      mask = Array.new(40 * 40, 0)
      paint_mask(mask, 40, region.rects)
      paint_mask(mask, 40, hole.rects)
      mask.all?(1).should be_true
    end
  end

  it "ignores empty rectangles" do
    region = Region.new
    region.add(Rect.new(4, 4, 0, 10))
    region.empty?.should be_true
  end
end

describe "partial redraws" do
  {120_u32, 150_u32, 180_u32, 96_u32}.each do |units|
    it "match a full repaint at scale #{units / 120}" do
      with_app do |app, mock|
        random = Random.new(units)
        style = WindowUtil::Window::Style.new(background: Color.new(0x20406080_u32), radius: 14)
        window = app.window(size: {160, 120}, style: style)
        scene = Array.new(6) { random_box(random) }
        painted = nil.as(Canvas?)
        partial = 0
        window.on_draw do |canvas|
          painted = canvas
          partial += 1 if canvas.damage.sum { |rect| rect.width * rect.height } < canvas.pixels.size
          paint(canvas, scene)
        end
        done = run_app(app)
        mock.wait("wl_surface.commit")
        mock.send(mock.object("wp_fractional_scale_v1"), 0, [units])
        mock.configure_toplevel(0, 0, 1_u32)
        busy = [] of UInt32
        60.times do |round|
          mock.wait("wl_surface.commit", round + 2)
          busy << mock.wait("wl_surface.attach", round + 1).args[0]
          canvas = painted.not_nil!
          reference = Canvas.new(Slice(UInt32).new(canvas.pixels.size), canvas.pixel_width, canvas.pixel_height, canvas.scale)
          reference.clear(style.background)
          paint(reference, scene)
          reference.clip_corners(14)
          (canvas.pixels == reference.pixels).should be_true

          while busy.size > 2 || (busy.size > 0 && random.rand(3) == 0)
            mock.send(busy.delete_at(random.rand(busy.size)), 0)
          end
          mock.settle
          random.rand(1..3).times do
            index = random.rand(scene.size)
            old = scene[index]
            box = scene[index] = random_box(random)
            window.redraw(old.x, old.y, old.width, old.height)
            window.redraw(box.x, box.y, box.width, box.height)
          end
          # Keeps every round drawing, even when the boxes lie outside the window.
          window.redraw(0, 0, 1, 1)
          mock.send(mock.wait("wl_surface.frame", round + 1).args[0], 0, [0_u32])
        end
        partial.should be > 30
        app.stop
        finish_app(done)
      end
    end
  end

  it "report each distant change to the compositor, rounded outward" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.send(mock.object("wp_fractional_scale_v1"), 0, [180_u32])
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      damage_requests(mock).should eq([[0, 0, 600, 450]])
      window.redraw(1, 1, 2, 2)
      window.redraw(390, 290, 50, 50)
      window.redraw(500, 500, 10, 10)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      mock.wait("wl_surface.commit", 3)
      damage_requests(mock)[1..].sort.should eq([[1, 1, 4, 4], [585, 435, 15, 15]])
      app.stop
      finish_app(done)
    end
  end

  it "give way to a full redraw" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      window.redraw(1, 1, 2, 2)
      window.redraw
      window.redraw(9, 9, 2, 2)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      mock.wait("wl_surface.commit", 3)
      damage_requests(mock)[1..].should eq([[0, 0, 400, 300]])
      app.stop
      finish_app(done)
    end
  end

  it "keep damage requested while drawing for the next frame" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      draws = 0
      window.on_draw do
        draws += 1
        window.redraw(5, 6, 7, 8) if draws == 1
      end
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      mock.wait("wl_surface.commit", 3)
      damage_requests(mock).should eq([[0, 0, 400, 300], [5, 6, 7, 8]])
      app.stop
      finish_app(done)
    end
  end

  it "keep damage while every buffer is in use" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      3.times do |index|
        mock.wait("wl_surface.commit", index + 2)
        window.redraw(index * 20, 0, 5, 5)
        mock.send(mock.wait("wl_surface.frame", index + 1).args[0], 0, [0_u32])
      end
      mock.settle
      mock.names.count("wl_surface.attach").should eq(3)
      window.redraw(200, 100, 5, 5)
      mock.settle
      mock.send(mock.wait("wl_surface.attach").args[0], 0)
      mock.wait("wl_surface.commit", 5)
      damage_requests(mock).last(2).sort.should eq([[40, 0, 5, 5], [200, 100, 5, 5]])
      app.stop
      finish_app(done)
    end
  end

  it "pass the damage to render blocks" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      frames = [] of Array(Rect)
      window.on_render { |frame| frames << frame.damage.to_a }
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      window.redraw(10, 20, 30, 40)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      mock.wait("wl_surface.commit", 3)
      frames.should eq([[Rect.new(0, 0, 400, 300)], [Rect.new(10, 20, 30, 40)]])
      app.stop
      finish_app(done)
    end
  end

  it "repaint everything after a render block raised" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      frames = [] of Array(Rect)
      window.on_render do |frame|
        frames << frame.damage.to_a
        raise "render failed" if frames.size == 2
      end
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      window.redraw(10, 20, 30, 40)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      done.receive.try(&.message).should eq("render failed")

      # The failed frame was never committed, so its callback can't arrive.
      done = run_app(app)
      window.redraw(1, 2, 3, 4)
      mock.wait("wl_surface.commit", 3)
      frames.should eq([[Rect.new(0, 0, 400, 300)], [Rect.new(10, 20, 30, 40)], [Rect.new(0, 0, 400, 300)]])
      app.stop
      finish_app(done)
    end
  end

  it "repaint everything after a draw block raised" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      frames = [] of Array(Rect)
      window.on_draw do |canvas|
        frames << canvas.damage.to_a
        raise "draw failed" if frames.size == 2
      end
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      window.redraw(10, 20, 30, 40)
      mock.send(mock.wait("wl_surface.frame").args[0], 0, [0_u32])
      done.receive.try(&.message).should eq("draw failed")

      done = run_app(app)
      window.redraw(1, 2, 3, 4)
      mock.wait("wl_surface.commit", 3)
      frames.last.should eq([Rect.new(0, 0, 400, 300)])
      app.stop
      finish_app(done)
    end
  end

  it "are not caused by a new minimum size" do
    with_app do |app, mock|
      window = app.window(size: {400, 300})
      done = run_app(app)
      mock.wait("wl_surface.commit")
      mock.configure_toplevel(0, 0, 1_u32)
      mock.wait("wl_surface.commit", 2)
      window.min_size = {100, 100}
      mock.wait("wl_surface.commit", 3)
      mock.names.count("wl_surface.attach").should eq(1)
      app.stop
      finish_app(done)
    end
  end
end
