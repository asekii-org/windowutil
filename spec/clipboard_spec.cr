require "./input_rig"

private CLIPBOARDS = MockCompositor::INPUT.merge({
  "wl_data_device_manager"                  => 3_u32,
  "zwp_primary_selection_device_manager_v1" => 1_u32,
})

private UTF8 = "text/plain;charset=utf-8"

# Requests and event opcodes in which the two clipboards differ.
private record Names, device : String, offer : String, source : String, create : String,
  send : Int32, cancelled : Int32, selection : Int32

private DATA = Names.new("wl_data_device", "wl_data_offer", "wl_data_source",
  "wl_data_device_manager.create_data_source", send: 1, cancelled: 2, selection: 5)

private PRIMARY = Names.new("zwp_primary_selection_device_v1", "zwp_primary_selection_offer_v1",
  "zwp_primary_selection_source_v1", "zwp_primary_selection_device_manager_v1.create_source",
  send: 0, cancelled: 1, selection: 1)

private def press(rig : Rig, serial : Int32 = 9) : Nil
  rig.enter_pointer
  rig.pointer(3, serial, 0, LEFT, 1)
  rig.pointer(5)
  rig.mock.wait_until("a press") { rig.kinds.includes?("PointerPressed") || !rig.app.seats.first.last_serial.nil? }
end

private def offer(rig : Rig, names : Names, *types) : UInt32
  id = rig.mock.introduce(rig.mock.object(names.device), 0, names.offer)
  types.each { |type| rig.device(names.offer, 0, type) }
  id
end

private def select_offer(rig : Rig, names : Names, *types) : UInt32
  id = offer(rig, names, *types)
  rig.device(names.device, names.selection, id)
  rig.mock.settle
  id
end

# Returns the string argument that starts at word *index*.
private def text(args : Array(UInt32), index : Int32 = 0) : String
  bytes = args[(index + 1)..].to_unsafe.as(UInt8*).to_slice(args[index].to_i - 1)
  String.new(bytes)
end

private def requested(rig : Rig, names : Names, mime_type : String) : String
  reader, writer = IO.pipe(read_blocking: false, write_blocking: false)
  rig.hand(rig.mock.object(names.source), names.send, writer, mime_type)
  writer.close
  reader.read_timeout = 5.seconds
  reader.gets_to_end
ensure
  reader.try(&.close)
end

private def descriptors : Int32
  Dir.children("/proc/self/fd").size
end

describe WindowUtil::Window::Clipboard do
  {DATA, PRIMARY}.each do |names|
    context names.device do
      clipboard = ->(rig : Rig) : WindowUtil::Window::Clipboard do
        seat = rig.app.seats.first
        names == DATA ? seat.clipboard : seat.primary_selection
      end

      it "offers a copy with the serial of the last press" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          clipboard.call(rig).copy("early").should be_false
          press(rig, serial: 9)
          clipboard.call(rig).copy("hello").should be_true

          set = rig.mock.wait("#{names.device}.set_selection")
          set.args.should eq [rig.created(names.create), 9_u32]
          offers = rig.mock.requests.select(&.name.==("#{names.source}.offer"))
          offers.map { |request| text(request.args) }.should eq [UTF8, "text/plain", "UTF8_STRING"]
          rig.mock.names.count(names.create).should eq 1
        end
      end

      it "still copies after the pressed window closed" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          press(rig, serial: 12)
          rig.windows[0].close
          clipboard.call(rig).copy("hello").should be_true
          rig.mock.wait("#{names.device}.set_selection").args[1].should eq 12
        end
      end

      it "sends more than a pipe holds" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          press(rig)
          big = "0123456789" * 30_000
          clipboard.call(rig).copy(big)
          rig.mock.wait("#{names.device}.set_selection")
          (requested(rig, names, UTF8) == big).should be_true
        end
      end

      it "closes the pipe for a type it does not have" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          press(rig)
          clipboard.call(rig).copy("hello")
          rig.mock.wait("#{names.device}.set_selection")
          requested(rig, names, "image/png").should eq ""
        end
      end

      it "keeps a replaced source until it is cancelled" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          press(rig)
          clipboard.call(rig).copy("one")
          clipboard.call(rig).copy("two")
          rig.mock.wait("#{names.device}.set_selection", 2)
          rig.mock.settle
          rig.mock.names.should_not contain "#{names.source}.destroy"

          first = rig.created(names.create, 0)
          rig.mock.send(first, names.cancelled)
          rig.mock.wait("#{names.source}.destroy").id.should eq first
          requested(rig, names, UTF8).should eq "two"
        end
      end

      it "knows its own content until another program replaces it" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          clipboard.call(rig).copied.should be_nil
          payload = WindowUtil::Window::Payload.text("mine")
          clipboard.call(rig).copy(payload).should be_false
          clipboard.call(rig).copied.should be_nil

          press(rig)
          2.times { clipboard.call(rig).copy(payload).should be_true }
          rig.mock.wait("#{names.device}.set_selection", 2)
          rig.mock.send(rig.created(names.create, 0), names.cancelled)
          rig.mock.wait("#{names.source}.destroy")
          clipboard.call(rig).copied.should be(payload)

          rig.mock.send(rig.created(names.create, 1), names.cancelled)
          rig.mock.wait("#{names.source}.destroy", 2)
          clipboard.call(rig).copied.should be_nil

          clipboard.call(rig).copy(payload).should be_true
          clipboard.call(rig).clear.should be_true
          clipboard.call(rig).copied.should be_nil
        end
      end

      it "clears the content" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          clipboard.call(rig).clear.should be_false
          press(rig, serial: 4)
          clipboard.call(rig).clear.should be_true
          rig.mock.wait("#{names.device}.set_selection").args.should eq [0_u32, 4_u32]
        end
      end

      it "reads text in the best type" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          select_offer(rig, names, "text/html", "text/plain", UTF8)
          clipboard.call(rig).mime_types.should eq ["text/html", "text/plain", UTF8]
          clipboard.call(rig).text?.should be_true

          pasted = nil
          clipboard.call(rig).read_text { |content| pasted = content }.should be_true
          request = rig.mock.wait("#{names.offer}.receive")
          text(request.args).should eq UTF8
          pipe = request.pipe.not_nil!
          pipe << "gr"
          pipe.flush
          rig.mock.settle
          pasted.should be_nil
          pipe.write(Bytes[0xc3, 0xbc, 0xff])
          pipe.close
          rig.mock.wait_until("the paste") { !pasted.nil? }
          pasted.should eq "grü\u{fffd}"
        end
      end

      it "refuses a type that is not offered" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          clipboard.call(rig).read_text { }.should be_false
          select_offer(rig, names, "image/png")
          clipboard.call(rig).text?.should be_false
          clipboard.call(rig).read_text { }.should be_false
          clipboard.call(rig).read("text/html") { }.should be_false
          rig.mock.settle
          rig.mock.names.should_not contain "#{names.offer}.receive"
        end
      end

      it "gives up on a program that stalls" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          rig.app.transfers.timeout = 50.milliseconds
          select_offer(rig, names, UTF8)
          results = [] of String?
          clipboard.call(rig).read_text { |content| results << content }
          pipe = rig.mock.wait("#{names.offer}.receive").pipe
          rig.mock.wait_until("the timeout") { !results.empty? }
          results.should eq [nil]
          pipe.try(&.close)
        end
      end

      it "destroys offers that are replaced, emptied or never claimed" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          first = select_offer(rig, names, UTF8)
          second = select_offer(rig, names, UTF8)
          rig.mock.wait("#{names.offer}.destroy").id.should eq first
          rig.device(names.device, names.selection, nil)
          rig.mock.wait("#{names.offer}.destroy", 2).id.should eq second
          clipboard.call(rig).mime_types.should be_empty

          unclaimed = offer(rig, names, UTF8)
          offer(rig, names, UTF8)
          rig.mock.wait("#{names.offer}.destroy", 3).id.should eq unclaimed
        end
      end

      it "finishes a read whose offer was replaced" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          select_offer(rig, names, UTF8)
          pasted = nil
          clipboard.call(rig).read_text { |content| pasted = content }
          pipe = rig.mock.wait("#{names.offer}.receive").pipe.not_nil!
          select_offer(rig, names, UTF8)
          pipe << "old"
          pipe.close
          rig.mock.wait_until("the paste") { !pasted.nil? }
          pasted.should eq "old"
        end
      end

      it "drops a read when the app closes" do
        called = false
        pipe = nil
        with_rig(POINTER, CLIPBOARDS) do |rig|
          select_offer(rig, names, UTF8)
          clipboard.call(rig).read_text { called = true }
          pipe = rig.mock.wait("#{names.offer}.receive").pipe
        end
        called.should be_false
        expect_raises(IO::Error) do
          pipe.not_nil!.write("late".to_slice)
          pipe.not_nil!.flush
        end
      end

      it "does not leak descriptors" do
        with_rig(POINTER, CLIPBOARDS) do |rig|
          press(rig)
          clipboard.call(rig).copy("hello")
          rig.mock.wait("#{names.device}.set_selection")
          select_offer(rig, names, UTF8)
          # Files that earlier examples dropped must not close while this counts.
          GC.collect
          before = descriptors
          done = 0
          20.times do |index|
            requested(rig, names, index.even? ? UTF8 : "image/png")
            clipboard.call(rig).read_text { done += 1 }
            rig.mock.wait("#{names.offer}.receive", index + 1).pipe.not_nil!.close
          end
          rig.mock.wait_until("all reads") { done == 20 }
          rig.mock.settle
          descriptors.should eq before
        end
      end
    end
  end

  it "asks for lazy content on every request" do
    with_rig(POINTER, CLIPBOARDS) do |rig|
      press(rig)
      made = 0
      payload = WindowUtil::Window::Payload.new.add("text/html") { "<b>#{made += 1}</b>" }
      rig.app.seats.first.clipboard.copy(payload).should be_true
      rig.mock.wait("wl_data_device.set_selection")
      made.should eq 0
      requested(rig, DATA, "text/html").should eq "<b>1</b>"
      requested(rig, DATA, "text/html").should eq "<b>2</b>"
      rig.app.seats.first.clipboard.copy(WindowUtil::Window::Payload.new).should be_false
    end
  end

  it "copies after gaining keyboard focus without a press" do
    with_rig(KEYBOARD, CLIPBOARDS) do |rig|
      rig.load_keymap("a, A")
      clipboard = rig.app.seats.first.clipboard
      clipboard.copy(WindowUtil::Window::Payload.text("x")).should be_false
      rig.enter_keyboard
      rig.mock.wait_until("focus") { rig.events.any?(Event::FocusGained) }
      clipboard.copy(WindowUtil::Window::Payload.text("x")).should be_true
      rig.mock.wait("wl_data_device.set_selection")
    end
  end

  it "copies with the serial of the newest press or focus" do
    with_rig(POINTER | KEYBOARD, CLIPBOARDS) do |rig|
      rig.load_keymap("a, A")
      clipboard = rig.app.seats.first.clipboard
      press(rig, 9)
      rig.keyboard(1, 20, rig.surface, 0)
      rig.mock.wait_until("focus") { rig.events.any?(Event::FocusGained) }
      clipboard.copy("focus").should be_true
      rig.mock.wait("wl_data_device.set_selection").args[1].should eq 20

      rig.pointer(3, 30, 0, LEFT, 1)
      rig.pointer(5)
      rig.mock.wait_until("a newer press") { rig.app.seats.first.last_serial == 30 }
      clipboard.copy("press").should be_true
      rig.mock.wait("wl_data_device.set_selection", 2).args[1].should eq 30
    end
  end

  it "gives away an end that blocks" do
    with_rig(POINTER, CLIPBOARDS) do |rig|
      flags = 0
      rig.app.transfers.read(->(_bytes : Bytes?) { }) { |pipe| flags = LibC.fcntl(pipe.fd, LibC::F_GETFL) }
      (flags & LibC::O_NONBLOCK).should eq 0
    end
  end

  it "does nothing without the protocols" do
    with_rig(POINTER) do |rig|
      press(rig)
      seat = rig.app.seats.first
      {seat.clipboard, seat.primary_selection}.each do |clipboard|
        clipboard.supported?.should be_false
        clipboard.copy("hello").should be_false
        clipboard.read_text { }.should be_false
        clipboard.mime_types.should be_empty
      end
    end
  end
end
