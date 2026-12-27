require "./input_rig"

private ACTIVATION = MockCompositor::INPUT.merge({"xdg_activation_v1" => 1_u32})
private VARIABLE   = "XDG_ACTIVATION_TOKEN"

private def string(args : Array(UInt32), index : Int32 = 0) : String
  String.new(args[(index + 1)..].to_unsafe.as(UInt8*).to_slice(args[index].to_i - 1))
end

private def press(rig : Rig, serial : Int32, index : Int32 = 0) : Nil
  rig.enter_pointer(index: index)
  rig.pointer(3, serial, 0, LEFT, 1)
  rig.pointer(5)
  rig.mock.wait_until("a press") { rig.app.seats.first.last_serial == serial.to_u32 }
end

private def count(rig : Rig, name : String) : Int32
  rig.mock.requests.count { |request| request.name == name }
end

private def with_startup_token(token : String, &) : Nil
  before = ENV[VARIABLE]?
  ENV[VARIABLE] = token
  begin
    yield
  ensure
    ENV[VARIABLE] = before
  end
end

describe "window activation" do
  it "requests a token with the latest click" do
    with_rig(POINTER, ACTIVATION) do |rig|
      press(rig, 42)
      tokens = [] of String?
      rig.windows[0].activation_token("org.example.other") { |token| tokens << token }
      rig.mock.wait("xdg_activation_token_v1.commit")
      rig.mock.wait("xdg_activation_token_v1.set_serial").args[0].should eq(42)
      string(rig.mock.wait("xdg_activation_token_v1.set_app_id").args).should eq("org.example.other")
      rig.mock.wait("xdg_activation_token_v1.set_surface").args.should eq([rig.surface(0)])

      rig.device("xdg_activation_token_v1", 0, "secret")
      rig.mock.wait("xdg_activation_token_v1.destroy")
      tokens.should eq(["secret"])
    end
  end

  it "requests a token with the latest key press" do
    with_rig(KEYBOARD, ACTIVATION) do |rig|
      rig.load_keymap("key <AC01> { [ a, A ] };")
      rig.enter_keyboard
      rig.key(30, 1)
      rig.mock.wait_until("a press") { !rig.app.seats.first.last_serial.nil? }
      rig.windows[0].activation_token { }
      rig.mock.wait("xdg_activation_token_v1.commit")
      rig.mock.wait("xdg_activation_token_v1.set_serial").args[0].should eq(rig.app.seats.first.last_serial)
      count(rig, "xdg_activation_token_v1.set_app_id").should eq(0)
    end
  end

  it "requests a token without user input" do
    with_rig(POINTER, ACTIVATION) do |rig|
      rig.windows[0].activation_token { }
      rig.mock.wait("xdg_activation_token_v1.commit")
      count(rig, "xdg_activation_token_v1.set_serial").should eq(0)
    end
  end

  it "keeps the click and the request of a closed window" do
    with_rig(POINTER, ACTIVATION) do |rig|
      press(rig, 42, index: 1)
      rig.windows[1].close
      tokens = [] of String?
      rig.windows[0].activation_token { |token| tokens << token }
      rig.mock.wait("xdg_activation_token_v1.commit")
      rig.mock.wait("xdg_activation_token_v1.set_serial").args[0].should eq(42)
      rig.windows[0].close
      rig.device("xdg_activation_token_v1", 0, "late")
      rig.mock.wait("xdg_activation_token_v1.destroy")
      tokens.should eq(["late"])
    end
  end

  it "yields nil for an empty token" do
    with_rig(POINTER, ACTIVATION) do |rig|
      tokens = [] of String?
      rig.windows[0].activation_token { |token| tokens << token }
      rig.mock.wait("xdg_activation_token_v1.commit")
      rig.device("xdg_activation_token_v1", 0, "")
      rig.mock.wait("xdg_activation_token_v1.destroy")
      tokens.should eq([nil])
    end
  end

  it "asks for attention without a serial" do
    with_rig(POINTER, ACTIVATION) do |rig|
      rig.show
      press(rig, 42)
      rig.windows[0].request_attention.should be_true
      rig.mock.wait("xdg_activation_token_v1.commit")
      count(rig, "xdg_activation_token_v1.set_serial").should eq(0)
      rig.device("xdg_activation_token_v1", 0, "hint")
      args = rig.mock.wait("xdg_activation_v1.activate").args
      string(args).should eq("hint")
      args.last.should eq(rig.surface(0))
    end
  end

  it "ignores an attention token for a closed window" do
    with_rig(POINTER, ACTIVATION) do |rig|
      rig.show
      rig.windows[0].request_attention
      rig.mock.wait("xdg_activation_token_v1.commit")
      rig.windows[0].close
      rig.device("xdg_activation_token_v1", 0, "hint")
      rig.mock.wait("xdg_activation_token_v1.destroy")
      rig.mock.settle
      count(rig, "xdg_activation_v1.activate").should eq(0)
      rig.windows[0].activate("token").should be_false
      rig.windows[0].request_attention.should be_false
    end
  end

  it "does without the protocol" do
    with_rig(POINTER) do |rig|
      tokens = [] of String?
      rig.windows[0].activation_token { |token| tokens << token }
      tokens.should eq([nil])
      rig.windows[0].activate("token").should be_false
      rig.windows[0].request_attention.should be_false
    end
  end

  it "activates the first toplevel with the startup token" do
    with_startup_token("from-launcher") do
      with_app(MockCompositor::CORE.merge(ACTIVATION)) do |app, mock|
        ENV[VARIABLE]?.should be_nil
        app.window(WindowUtil::Window::Role::Toplevel.new("one", "one"), size: {400, 300})
        done = run_app(app)
        mock.wait("wl_surface.commit")
        mock.settle
        mock.requests.count { |request| request.name == "xdg_activation_v1.activate" }.should eq(0)

        mock.configure_toplevel(400, 300, 1_u32)
        args = mock.wait("xdg_activation_v1.activate").args
        string(args).should eq("from-launcher")

        app.window(WindowUtil::Window::Role::Toplevel.new("two", "two"), size: {400, 300})
        mock.wait("xdg_surface.get_toplevel", 2)
        mock.configure_toplevel(400, 300, 2_u32)
        mock.settle
        mock.requests.count { |request| request.name == "xdg_activation_v1.activate" }.should eq(1)
        app.stop
        finish_app(done)
      end
    end
  end

  it "keeps running until the token arrives after the last window closed" do
    with_app(MockCompositor::CORE.merge(ACTIVATION)) do |app, mock|
      window = app.window(WindowUtil::Window::Role::Toplevel.new("one", "one"), size: {400, 300})
      tokens = [] of String?
      window.activation_token { |token| tokens << token }
      window.close
      done = run_app(app)
      mock.wait("xdg_activation_token_v1.commit")
      mock.settle
      tokens.should be_empty
      mock.send(mock.object("xdg_activation_token_v1"), 0, [5_u32, 0x65746164_u32, 0_u32])
      finish_app(done)
      tokens.should eq(["date"])
    end
  end

  it "calls the block without a token when the app closes first" do
    with_app(MockCompositor::CORE.merge(ACTIVATION)) do |app, mock|
      window = app.window(WindowUtil::Window::Role::Toplevel.new("one", "one"), size: {400, 300})
      tokens = [] of String?
      window.activation_token { |token| tokens << token }
      app.close
      tokens.should eq([nil])
    end
  end
end
