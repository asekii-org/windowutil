require "./input_rig"

private alias Actions = WindowUtil::Window::DragActions
private alias Payload = WindowUtil::Window::Payload

private UTF8 = "text/plain;charset=utf-8"

private def transfers(version = 3_u32)
  MockCompositor::INPUT.merge({"wl_data_device_manager" => version})
end

private def press(rig, serial = 9)
  rig.enter_pointer
  rig.pointer(3, serial, 0, LEFT, 1)
  rig.pointer(5)
  rig.mock.wait_until("a press") { !rig.app.seats.first.last_serial.nil? }
end

private def offer(rig, *types, actions = 3)
  id = rig.mock.introduce(rig.mock.object("wl_data_device"), 0, "wl_data_offer")
  types.each { |type| rig.device("wl_data_offer", 0, type) }
  rig.device("wl_data_offer", 1, actions) if actions > 0
  id
end

private def enter(rig, id, index = 0, serial = 5)
  rig.device("wl_data_device", 1, serial, rig.surface(index), 10.0, 20.0, id)
end

private def seen(rig, kind)
  rig.mock.wait_until(kind) { rig.kinds.includes?(kind) }
end

private def text(args, index = 0)
  bytes = args[(index + 1)..].to_unsafe.as(UInt8*).to_slice(args[index].to_i - 1)
  String.new(bytes)
end

private def names(rig)
  rig.mock.requests.map(&.name)
end

# Accepts text on entry and runs *dropped* on the drop.
private def target(rig, actions = Actions::Copy, &dropped : WindowUtil::Window::DragOffer ->)
  rig.hook = ->(event : Event::Any) do
    case event
    when Event::DragEntered then event.drag.accept_text(actions)
    when Event::Dropped     then dropped.call(event.drag)
    end
    nil
  end
end

private def answer(rig, content)
  pipe = rig.mock.wait("wl_data_offer.receive").pipe.not_nil!
  pipe << content
  pipe.close
end

describe "WindowUtil::Window drag-and-drop" do
  describe "as a target" do
    it "accepts with the serial of the enter and one preferred action" do
      with_rig(POINTER, transfers) do |rig|
        target(rig, Actions::All) { }
        enter(rig, offer(rig, "text/plain", UTF8))
        accept = rig.mock.wait("wl_data_offer.accept")
        accept.args[0].should eq(5)
        text(accept.args, 1).should eq(UTF8)
        rig.mock.wait("wl_data_offer.set_actions").args.to_a.should eq([3, 1])
      end
    end

    it "refuses by default and treats such a drop as a leave" do
      with_rig(POINTER, transfers) do |rig|
        enter(rig, offer(rig, UTF8))
        seen(rig, "DragEntered")
        rig.device("wl_data_device", 4)
        seen(rig, "DragLeft")
        rig.mock.wait("wl_data_offer.destroy")
        rig.kinds.should_not contain("Dropped")
        names(rig).should_not contain("wl_data_offer.accept")
        names(rig).should_not contain("wl_data_offer.finish")
      end
    end

    it "does not accept a type that is not offered" do
      with_rig(POINTER, transfers) do |rig|
        accepted = nil
        rig.hook = ->(event : Event::Any) do
          accepted = event.drag.accept("image/png") if event.is_a?(Event::DragEntered)
          nil
        end
        enter(rig, offer(rig, UTF8))
        seen(rig, "DragEntered")
        accepted.should be_false
      end
    end

    it "takes the acceptance back" do
      with_rig(POINTER, transfers) do |rig|
        rig.hook = ->(event : Event::Any) do
          case event
          when Event::DragEntered then event.drag.accept_text
          when Event::DragMoved   then event.drag.refuse
          end
          nil
        end
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_device", 3, 7, 30.0, 40.0)
        rig.mock.wait("wl_data_offer.accept", 2).args.to_a.should eq([5, 0])
        rig.mock.wait("wl_data_offer.set_actions", 2).args.to_a.should eq([0, 0])
      end
    end

    it "finishes after the reads, and ignores a leave after the drop" do
      with_rig(POINTER, transfers) do |rig|
        content = nil
        target(rig) { |drag| drag.read_text { |read| content = read } }
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_offer", 2, 1)
        rig.device("wl_data_device", 3, 7, 30.0, 40.0)
        rig.device("wl_data_device", 4)
        rig.device("wl_data_device", 2)
        rig.mock.wait("wl_data_offer.receive")
        rig.mock.settle
        names(rig).should_not contain("wl_data_offer.finish")
        names(rig).should_not contain("wl_data_offer.destroy")

        answer(rig, "héllo")
        rig.mock.wait("wl_data_offer.destroy")
        content.should eq("héllo")
        names(rig).last(2).should eq(["wl_data_offer.finish", "wl_data_offer.destroy"])
        rig.kinds.should_not contain("DragLeft")
        dropped = rig.events.select(Event::Dropped).first
        {dropped.x, dropped.y}.should eq({30.0, 40.0})
      end
    end

    it "does not finish when a read fails" do
      with_rig(POINTER, transfers) do |rig|
        rig.app.transfers.timeout = 50.milliseconds
        failed = false
        target(rig, Actions::Move) { |drag| drag.read_text { |read| failed = read.nil? } }
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_offer", 2, 2)
        rig.device("wl_data_device", 4)
        rig.mock.wait("wl_data_offer.destroy")
        failed.should be_true
        names(rig).should_not contain("wl_data_offer.finish")
      end
    end

    it "does not finish without a read" do
      with_rig(POINTER, transfers) do |rig|
        target(rig) { }
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_offer", 2, 1)
        rig.device("wl_data_device", 4)
        rig.mock.wait("wl_data_offer.destroy")
        names(rig).should_not contain("wl_data_offer.finish")
      end
    end

    it "does not finish without an agreed action" do
      with_rig(POINTER, transfers) do |rig|
        target(rig) { |drag| drag.read_text { } }
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_device", 4)
        answer(rig, "x")
        rig.mock.wait("wl_data_offer.destroy")
        names(rig).should_not contain("wl_data_offer.finish")
      end
    end

    it "copies without newer requests before version 3" do
      with_rig(POINTER, transfers(2_u32)) do |rig|
        action = nil
        content = nil
        target(rig) do |drag|
          action = drag.action
          drag.read_text { |read| content = read }
        end
        enter(rig, offer(rig, UTF8, actions: 0))
        rig.device("wl_data_device", 4)
        answer(rig, "old")
        rig.mock.wait("wl_data_offer.destroy")
        action.should eq(Actions::Copy)
        content.should eq("old")
        names(rig).should_not contain("wl_data_offer.set_actions")
        names(rig).should_not contain("wl_data_offer.finish")
      end
    end

    it "ignores a drag without content" do
      with_rig(POINTER, transfers) do |rig|
        enter(rig, nil)
        rig.device("wl_data_device", 3, 7, 30.0, 40.0)
        rig.device("wl_data_device", 4)
        rig.device("wl_data_device", 2)
        rig.mock.settle
        rig.kinds.select(&.starts_with?("Dr")).should be_empty
      end
    end

    it "keeps the offer of a closed window until the drag leaves" do
      with_rig(POINTER, transfers) do |rig|
        rig.hook = ->(event : Event::Any) do
          rig.windows[0].close if event.is_a?(Event::DragEntered)
          nil
        end
        enter(rig, offer(rig, UTF8))
        seen(rig, "DragEntered")
        rig.mock.settle
        names(rig).should_not contain("wl_data_offer.destroy")
        rig.device("wl_data_device", 2)
        rig.mock.wait("wl_data_offer.destroy")
        rig.kinds.should_not contain("DragLeft")
      end
    end

    it "completes a drop whose window closes in the handler" do
      with_rig(POINTER, transfers) do |rig|
        content = nil
        target(rig) do |drag|
          drag.read_text { |read| content = read }
          rig.windows[0].close
        end
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_offer", 2, 1)
        rig.device("wl_data_device", 4)
        answer(rig, "kept")
        rig.mock.wait("wl_data_offer.finish")
        content.should eq("kept")
      end
    end

    it "drops the callback when the app closes during a read" do
      with_rig(POINTER, transfers) do |rig|
        called = false
        target(rig) { |drag| drag.read_text { called = true } }
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_device", 4)
        rig.mock.wait("wl_data_offer.receive")
        rig.app.close
        called.should be_false
      end
    end

    it "keeps a held drop until it is finished" do
      with_rig(POINTER, transfers) do |rig|
        held = nil
        rig.hook = ->(event : Event::Any) do
          case event
          when Event::DragEntered then event.drag.accept(UTF8, Actions::All, Actions::Move)
          when Event::Dropped     then held = event.drag.tap(&.hold)
          end
          nil
        end
        enter(rig, offer(rig, UTF8))
        rig.mock.wait("wl_data_offer.set_actions").args.should eq([3, 2])
        rig.device("wl_data_offer", 2, 2)
        rig.device("wl_data_device", 4)
        rig.device("wl_data_device", 2)
        rig.mock.wait_until("the drop") { held }
        rig.mock.settle
        names(rig).should_not contain("wl_data_offer.finish")
        names(rig).should_not contain("wl_data_offer.destroy")

        offer = held.not_nil!
        offer.held?.should be_true
        offer.finish.should be_true
        rig.mock.wait("wl_data_offer.finish")
        rig.mock.wait("wl_data_offer.destroy")
        offer.finish.should be_false
      end
    end

    it "releases a refused held drop as failed" do
      with_rig(POINTER, transfers) do |rig|
        held = nil
        rig.hook = ->(event : Event::Any) do
          case event
          when Event::DragEntered then event.drag.accept(UTF8)
          when Event::Dropped     then held = event.drag.tap(&.hold)
          end
          nil
        end
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_offer", 2, 1)
        rig.device("wl_data_device", 4)
        rig.mock.wait_until("the drop") { held }
        held.not_nil!.refuse
        rig.mock.wait("wl_data_offer.destroy")
        names(rig).should_not contain("wl_data_offer.finish")
      end
    end

    it "delivers a drop held before it was accepted" do
      with_rig(POINTER, transfers) do |rig|
        held = nil
        rig.hook = ->(event : Event::Any) do
          case event
          when Event::DragEntered then event.drag.hold
          when Event::Dropped     then held = event.drag
          end
          nil
        end
        enter(rig, offer(rig, UTF8))
        rig.device("wl_data_device", 4)
        rig.mock.wait_until("the drop") { held }
        held.not_nil!.finish
        rig.mock.wait("wl_data_offer.destroy")
        names(rig).should_not contain("wl_data_offer.finish")
      end
    end
  end

  describe "as an origin" do
    it "needs a held press, content and an action" do
      with_rig(POINTER, transfers) do |rig|
        rig.windows[0].begin_drag(Payload.text("x")).should be_false
        press(rig)
        rig.windows[0].begin_drag(Payload.new).should be_false
        rig.windows[0].begin_drag(Payload.text("x"), Actions::None).should be_false
        rig.windows[1].begin_drag(Payload.text("x")).should be_false
        rig.windows[0].begin_drag(Payload.text("x")).should be_true
      end
    end

    it "returns false without the global" do
      with_rig(POINTER) do |rig|
        rig.enter_pointer
        rig.pointer(3, 9, 0, LEFT, 1)
        rig.pointer(5)
        rig.mock.wait_until("a press") { !rig.app.seats.first.last_serial.nil? }
        rig.windows[0].begin_drag(Payload.text("x")).should be_false
      end
    end

    it "describes the source before starting" do
      with_rig(POINTER, transfers) do |rig|
        press(rig)
        rig.windows[0].begin_drag(Payload.new.add("a/b", "x"), Actions::All)
        start = rig.mock.wait("wl_data_device.start_drag")
        start.args.to_a.should eq([rig.mock.object("wl_data_source"), rig.surface(0), 0, 9])
        text(rig.mock.wait("wl_data_source.offer").args).should eq("a/b")
        rig.mock.wait("wl_data_source.set_actions").args.to_a.should eq([3])
        order = names(rig)
        order.index!("wl_data_source.set_actions").should be < order.index!("wl_data_device.start_drag")
      end
    end

    it "shows the picture after the start and removes it at the drop" do
      with_rig(POINTER, transfers) do |rig|
        press(rig)
        drawn = nil
        rig.windows[0].begin_drag(Payload.text("x"), width: 80, height: 24) do |canvas|
          drawn = {canvas.width, canvas.height}
        end
        icon = rig.mock.wait("wl_data_device.start_drag").args[2]
        icon.should_not eq(0)
        drawn.should eq({80, 24})
        after = -> do
          requests = rig.mock.requests
          start = requests.index! { |request| request.name == "wl_data_device.start_drag" }
          requests[start..].select { |request| request.id == icon }.map(&.name)
        end
        rig.mock.wait_until("the icon") { after.call.includes?("wl_surface.commit") }
        after.call.should contain("wl_surface.attach")

        rig.device("wl_data_source", 3)
        rig.mock.wait_until("its end") { after.call.includes?("wl_surface.destroy") }
        names(rig).should_not contain("wl_data_source.destroy")
      end
    end

    it "serves the content after its window has closed" do
      with_rig(POINTER, transfers) do |rig|
        press(rig)
        rig.windows[0].begin_drag(Payload.text("late"))
        rig.mock.wait("wl_data_device.start_drag")
        rig.windows[0].close

        reader, writer = IO.pipe(read_blocking: false, write_blocking: false)
        rig.hand(rig.mock.object("wl_data_source"), 1, writer, UTF8)
        writer.close
        reader.read_timeout = 5.seconds
        reader.gets_to_end.should eq("late")
        reader.close

        rig.device("wl_data_source", 4)
        rig.mock.wait("wl_data_source.destroy")
      end
    end

    it "reports the last action when the target is done" do
      with_rig(POINTER, transfers) do |rig|
        press(rig)
        rig.windows[0].begin_drag(Payload.text("x"), Actions::All)
        rig.mock.wait("wl_data_device.start_drag")
        rig.device("wl_data_source", 5, 1)
        rig.device("wl_data_source", 5, 2)
        rig.device("wl_data_source", 3)
        rig.mock.settle
        rig.kinds.should_not contain("DragFinished")
        rig.device("wl_data_source", 4)
        seen(rig, "DragFinished")
        rig.events.select(Event::DragFinished).first.action.should eq(Actions::Move)
        rig.mock.wait("wl_data_source.destroy")
      end
    end

    it "reports what the target does before the drag ends" do
      with_rig(POINTER, transfers) do |rig|
        press(rig)
        rig.windows[0].begin_drag(Payload.text("hi"), Actions::All).should be_true
        rig.mock.wait("wl_data_device.start_drag")
        rig.device("wl_data_source", 5, 2)
        rig.device("wl_data_source", 3)
        rig.mock.wait_until("the release") { rig.events.any?(Event::DragReleased) }
        rig.events.select(Event::DragActionChanged).last.action.should eq(Actions::Move)
        rig.events.any?(Event::DragFinished).should be_false
      end
    end

    it "sends deferred content once it is answered" do
      with_rig(POINTER, transfers) do |rig|
        request = nil
        payload = Payload.new
        payload.defer(UTF8) { |asked| request = asked }
        press(rig)
        rig.windows[0].begin_drag(payload).should be_true
        rig.mock.wait("wl_data_device.start_drag")
        reader, writer = IO.pipe(read_blocking: false, write_blocking: false)
        rig.hand(rig.mock.object("wl_data_source"), 1, writer, UTF8)
        writer.close
        rig.mock.wait_until("the request") { request }
        asked = request.not_nil!
        asked.mime_type.should eq(UTF8)
        asked.reply("later").should be_true
        asked.reply("again").should be_false
        reader.read_timeout = 5.seconds
        reader.gets_to_end.should eq("later")
        reader.close
      end
    end

    it "reports a cancelled drag without an action" do
      with_rig(POINTER, transfers) do |rig|
        press(rig)
        rig.windows[0].begin_drag(Payload.text("x"))
        rig.mock.wait("wl_data_device.start_drag")
        rig.device("wl_data_source", 5, 1)
        rig.device("wl_data_source", 2)
        seen(rig, "DragFinished")
        rig.events.select(Event::DragFinished).first.action.should eq(Actions::None)
      end
    end

    it "keeps an old source until the next drag before version 3" do
      with_rig(POINTER, transfers(2_u32)) do |rig|
        press(rig)
        rig.windows[0].begin_drag(Payload.text("x"))
        rig.mock.wait("wl_data_device.start_drag")
        names(rig).should_not contain("wl_data_source.set_actions")
        names(rig).should_not contain("wl_data_source.destroy")
        rig.windows[0].begin_drag(Payload.text("y"))
        rig.mock.wait("wl_data_device.start_drag", 2)
        rig.mock.wait("wl_data_source.destroy")
      end
    end
  end
end
