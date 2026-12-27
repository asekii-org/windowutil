require "./input_rig"

private EXTRAS   = MockCompositor::INPUT.merge({"zwp_text_input_manager_v3" => 1_u32})
private KEYBOARD = 2_u32

private alias Event = WindowUtil::Window::Event
private alias Field = WindowUtil::Window::TextInput
private alias Purpose = WindowUtil::Window::TextPurpose

private def ime(rig, opcode, *args) : Nil
  rig.device("zwp_text_input_v3", opcode, *args)
end

private def requests(rig) : Array(String)
  rig.mock.settle
  rig.mock.requests.map(&.name).select(&.starts_with?("zwp_text_input_v3.")).map(&.lchop("zwp_text_input_v3."))
end

private def commits(rig) : Int32
  requests(rig).count("commit")
end

# Runs a rig whose window has *field* focused, after its first commit.
private def with_field(field = Field.new(1, 2, 3, 4), &)
  with_rig(0_u32, EXTRAS) do |rig|
    rig.mock.wait("zwp_text_input_manager_v3.get_text_input")
    rig.windows[0].text_input = field
    ime(rig, 0, rig.surface)
    rig.mock.wait("zwp_text_input_v3.commit")
    yield rig
  end
end

private def texts(rig) : Array(Event::Any)
  rig.events.select { |event| event.is_a?(Event::Text) }
end

private def wait_texts(rig, count : Int32) : Array(Event::Any)
  rig.mock.wait_until("#{count} text events, got #{rig.kinds}") { texts(rig).size >= count }
  texts(rig)
end

describe WindowUtil::Window::TextInput do
  it "rejects offsets outside the text or inside a character" do
    expect_raises(ArgumentError) { Field.new(0, 0, 1, 1, text: "é", cursor: 1) }
    expect_raises(ArgumentError) { Field.new(0, 0, 1, 1, text: "é", cursor: 3) }
    expect_raises(ArgumentError) { Field.new(0, 0, 1, 1, text: "é", cursor: 2, anchor: -1) }
    expect_raises(ArgumentError) { Field.new(0, 0, 1, 1, cursor: 1) }
    expect_raises(ArgumentError) { Field.new(0, 0, 1, 1, text: "a\0b") }
    Field.new(0, 0, 1, 1, text: "é", cursor: 2).anchor.should eq 2
  end

  it "shares at most 4000 bytes of whole characters around the cursor" do
    text = "é" * 5000
    {0, 5000, 10_000}.each do |cursor|
      part, at, anchor = Field.new(0, 0, 1, 1, text: text, cursor: cursor).surrounding.not_nil!
      part.bytesize.should be <= 4000
      part.bytesize.should be > 3990
      part.valid_encoding?.should be_true
      Field.boundary?(part, at).should be_true
      anchor.should eq at
    end
    part, at, anchor = Field.new(0, 0, 1, 1, text: text, cursor: 10_000, anchor: 0).surrounding.not_nil!
    at.should eq part.bytesize
    anchor.should eq 0
  end
end

describe "WindowUtil::Window#text_input=" do
  it "enables the field when the input method enters the window" do
    with_rig(0_u32, EXTRAS) do |rig|
      rig.mock.wait("zwp_text_input_manager_v3.get_text_input")
      rig.windows[0].text_input = Field.new(1, 2, 3, 4, text: "héy", cursor: 3, purpose: Purpose::Email)
      requests(rig).should be_empty
      ime(rig, 0, rig.surface)
      rig.mock.wait("zwp_text_input_v3.commit")
      requests(rig).should eq %w[enable set_content_type set_surrounding_text set_cursor_rectangle commit]
      rig.mock.wait("zwp_text_input_v3.set_content_type").args.should eq [0_u32, 6_u32]
      rig.mock.wait("zwp_text_input_v3.set_cursor_rectangle").args.should eq [1_u32, 2_u32, 3_u32, 4_u32]
      rig.mock.wait("zwp_text_input_v3.set_surrounding_text").args.last(2).should eq [3_u32, 3_u32]
    end
  end

  it "sends nothing for a window without a field" do
    with_rig(0_u32, EXTRAS) do |rig|
      rig.mock.wait("zwp_text_input_manager_v3.get_text_input")
      ime(rig, 0, rig.surface)
      ime(rig, 3, "x")
      ime(rig, 5, 0)
      requests(rig).should be_empty
      texts(rig).should be_empty
    end
  end

  it "updates the same field, and enables it again when its kind changes" do
    with_field(Field.new(1, 2, 3, 4, text: "a", cursor: 1)) do |rig|
      window = rig.windows[0]
      window.text_input = Field.new(1, 2, 3, 4, text: "ab", cursor: 2)
      rig.mock.wait("zwp_text_input_v3.commit", 2)
      requests(rig).last(4).should eq %w[set_text_change_cause set_surrounding_text set_cursor_rectangle commit]
      rig.mock.wait("zwp_text_input_v3.set_text_change_cause").args.should eq [1_u32]
      window.text_input = Field.new(1, 2, 3, 4, text: "ab", cursor: 2, purpose: Purpose::Url)
      rig.mock.wait("zwp_text_input_v3.commit", 3)
      requests(rig).count("enable").should eq 2
      window.text_input = nil
      rig.mock.wait("zwp_text_input_v3.commit", 4)
      requests(rig).last(2).should eq %w[disable commit]
    end
  end

  it "applies a batch at done, in the protocol's order" do
    with_field(Field.new(1, 2, 3, 4, text: "añb", cursor: 3)) do |rig|
      ime(rig, 2, "né", 1, 3)
      rig.mock.settle
      texts(rig).should be_empty
      ime(rig, 5, 1)
      first = wait_texts(rig, 1)[0].as(Event::PreeditChanged)
      first.text.should eq "né"
      first.selection.should eq 1...3

      ime(rig, 2, "z", -1, -1)
      ime(rig, 3, "日本")
      ime(rig, 4, 2, 9)
      ime(rig, 5, 1)
      _, cleared, deleted, committed, shown = wait_texts(rig, 5)
      cleared.as(Event::PreeditChanged).text.should eq ""
      deleted = deleted.as(Event::TextDeleted)
      {deleted.before, deleted.after}.should eq({2, 1})
      committed.as(Event::TextCommitted).text.should eq "日本"
      shown.as(Event::PreeditChanged).selection.should be_nil
    end
  end

  it "clears the preedit on a done without one, and on leave" do
    with_field do |rig|
      ime(rig, 2, "a", 1, 1)
      ime(rig, 5, 1)
      ime(rig, 2, nil, 0, 0)
      ime(rig, 5, 1)
      wait_texts(rig, 2)[1].as(Event::PreeditChanged).text.should eq ""
      ime(rig, 2, "b", 1, 1)
      ime(rig, 5, 1)
      ime(rig, 1, rig.surface)
      wait_texts(rig, 4)[3].as(Event::PreeditChanged).text.should eq ""
      rig.mock.wait("zwp_text_input_v3.disable")
    end
  end

  it "applies a stale done but holds new state until a matching one" do
    with_field(Field.new(1, 2, 3, 4, text: "", cursor: 0)) do |rig|
      window = rig.windows[0]
      window.text_input = Field.new(1, 2, 3, 4, text: "a", cursor: 1)
      rig.mock.wait("zwp_text_input_v3.commit", 2)
      ime(rig, 3, "b")
      ime(rig, 5, 1)
      wait_texts(rig, 1)[0].as(Event::TextCommitted).text.should eq "b"
      window.text_input = Field.new(1, 2, 3, 4, text: "ab", cursor: 2)
      commits(rig).should eq 2
      ime(rig, 5, 2)
      rig.mock.wait("zwp_text_input_v3.commit", 3)
      rig.mock.requests.reverse_each.find!(&.name.==("zwp_text_input_v3.set_surrounding_text")).args.last(2).should eq [2_u32, 2_u32]
    end
  end

  it "answers a batch with one commit caused by the input method" do
    with_field(Field.new(1, 2, 3, 4, text: "ab", cursor: 2)) do |rig|
      window = rig.windows[0]
      rig.hook = ->(event : Event::Any) do
        case event
        when Event::TextDeleted   then window.text_input = Field.new(1, 2, 3, 4, text: "a", cursor: 1)
        when Event::TextCommitted then window.text_input = Field.new(1, 2, 3, 4, text: "ac", cursor: 2)
        end
        nil
      end
      ime(rig, 4, 1, 0)
      ime(rig, 3, "c")
      ime(rig, 5, 1)
      rig.mock.wait("zwp_text_input_v3.commit", 2)
      commits(rig).should eq 2
      rig.mock.wait("zwp_text_input_v3.set_text_change_cause").args.should eq [0_u32]
    end
  end

  it "stops when a handler closes the window" do
    with_field do |rig|
      window = rig.windows[0]
      rig.hook = ->(event : Event::Any) do
        window.close if event.is_a?(Event::TextCommitted)
        nil
      end
      ime(rig, 3, "a")
      ime(rig, 2, "b", 0, 0)
      ime(rig, 5, 1)
      rig.mock.wait("zwp_text_input_v3.disable")
      rig.mock.settle
      texts(rig).size.should eq 1
      names = rig.mock.requests.map(&.name)
      names.index!("zwp_text_input_v3.disable").should be < names.index!("wl_surface.destroy")
    end
  end

  it "stops key repeat when a preedit starts" do
    with_rig(KEYBOARD, EXTRAS) do |rig|
      rig.mock.wait("zwp_text_input_manager_v3.get_text_input")
      rig.windows[0].text_input = Field.new(1, 2, 3, 4)
      rig.load_keymap("a, A")
      rig.keyboard(5, 50, 150)
      rig.enter_keyboard
      ime(rig, 0, rig.surface)
      rig.mock.wait("zwp_text_input_v3.commit")
      rig.key(30, 1)
      ime(rig, 2, "a", 1, 1)
      ime(rig, 5, 1)
      wait_texts(rig, 1)
      sleep 300.milliseconds
      rig.events.count(&.is_a?(Event::KeyPressed)).should eq 1
    end
  end

  it "raises without the protocol" do
    with_rig(0_u32) do |rig|
      rig.windows[0].text_input = nil
      expect_raises(WindowUtil::Window::MissingProtocol) { rig.windows[0].text_input = Field.new(1, 2, 3, 4) }
    end
  end
end
