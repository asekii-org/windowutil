require "./input_rig"

private alias Role = WindowUtil::Window::Role
private alias Placement = WindowUtil::Window::Placement
private alias InvalidParent = WindowUtil::Window::InvalidParent

private DIALOGS = MockCompositor::INPUT.merge({"xdg_wm_dialog_v1" => 1_u32})

private def press(rig : Rig, serial : Int32 = 42, index : Int32 = 0) : Nil
  before = rig.log.count(&.[1].is_a?(Event::ButtonPressed))
  rig.enter_pointer(index: index)
  rig.pointer(3, serial, 0, LEFT, 1)
  rig.pointer(5)
  rig.mock.wait_until("the press") { rig.log.count(&.[1].is_a?(Event::ButtonPressed)) > before }
end

private def menu(rig : Rig, parent : WindowUtil::Window) : WindowUtil::Window
  rig.open(Role::Popup.menu(parent, Placement.below(10, 20, 80, 30)))
end

private def tooltip(rig : Rig, parent : WindowUtil::Window) : WindowUtil::Window
  rig.open(Role::Popup.tooltip(parent, Placement.at(10, 20)))
end

# Returns the logged dismissals as window indexes.
private def dismissed(rig : Rig) : Array(Int32)
  rig.log.select(&.[1].is_a?(Event::Dismissed)).map(&.[0])
end

private def position(rig : Rig, name : String, id : UInt32? = nil) : Int32
  rig.mock.requests.index! { |request| request.name == name && (id.nil? || request.id == id) }
end

describe WindowUtil::Window::Role::Popup do
  describe "a menu" do
    it "is placed against the parent and mapped once configured" do
      with_rig(POINTER) do |rig|
        rig.show
        menu(rig, rig.windows[0])
        rig.mock.wait("wl_surface.commit", 3)
        rig.mock.wait("xdg_positioner.set_size").args.should eq([200, 100])
        rig.mock.wait("xdg_positioner.set_anchor_rect").args.should eq([10, 20, 80, 30])
        rig.mock.wait("xdg_surface.get_popup").args[1].should eq(rig.created("xdg_wm_base.get_xdg_surface"))
        rig.mock.settle
        rig.mock.requests.any? { |r| r.name == "wl_surface.attach" && r.id == rig.surface(2) }.should be_false
        rig.show_popup(0, 2)
        rig.mock.wait_until("the menu buffer") do
          rig.mock.requests.any? { |r| r.name == "wl_surface.attach" && r.id == rig.surface(2) }
        end
      end
    end

    it "grabs with the button serial before its first commit" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig, 42)
        menu(rig, rig.windows[0])
        rig.mock.wait("xdg_popup.grab").args.should eq([rig.mock.object("wl_seat"), 42])
        rig.mock.wait("wl_surface.commit", 3)
        rig.mock.settle
        position(rig, "xdg_popup.grab").should be < position(rig, "wl_surface.commit", rig.surface(2))
      end
    end

    it "grabs with the serial of a later key press" do
      with_rig(POINTER | KEYBOARD) do |rig|
        rig.show
        rig.load_keymap("a, A")
        press(rig, 42)
        rig.enter_keyboard
        rig.keyboard(3, 43, 0, 30, 1)
        rig.mock.wait_until("the key") { rig.kinds.includes?("KeyPressed") }
        menu(rig, rig.windows[0])
        rig.mock.wait("xdg_popup.grab").args.should eq([rig.mock.object("wl_seat"), 43])
      end
    end

    it "opens without a grab when nothing was pressed" do
      with_rig(POINTER) do |rig|
        rig.show
        parent = menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        press(rig, 42, index: 2)
        menu(rig, parent)
        rig.mock.wait("xdg_surface.get_popup", 2)
        rig.mock.settle
        rig.mock.names.should_not contain("xdg_popup.grab")
      end
    end

    it "is dismissed with its submenus, newest first" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        first = menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        second = menu(rig, first)
        rig.show_popup(1, 3)
        rig.mock.send(rig.created("xdg_surface.get_popup", 0), 1, [] of UInt32)
        rig.mock.wait("xdg_popup.destroy", 2)
        dismissed(rig).should eq([3, 2])
        first.closed?.should be_true
        second.closed?.should be_true
        rig.windows[0].closed?.should be_false
        popups = [1, 0].map { |index| rig.created("xdg_surface.get_popup", index) }
        rig.mock.requests.select(&.name.==("xdg_popup.destroy")).map(&.id).should eq(popups)
      end
    end

    it "stays open after a dismissal its close block refuses" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        popup = menu(rig, rig.windows[0])
        popup.on_close { false }
        rig.show_popup(0, 2)
        rig.mock.send(rig.created("xdg_surface.get_popup", 0), 1, [] of UInt32)
        rig.mock.wait_until("the dismissal") { dismissed(rig).size == 1 }
        rig.mock.settle
        popup.closed?.should be_false
        rig.mock.names.should_not contain("xdg_popup.destroy")
        popup.close
        rig.mock.wait("xdg_popup.destroy")
        dismissed(rig).size.should eq(1)
      end
    end

    it "closes before its parent without being dismissed" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        popup = menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        rig.windows[0].close
        rig.mock.wait("xdg_toplevel.destroy")
        popup.closed?.should be_true
        dismissed(rig).should be_empty
        position(rig, "xdg_popup.destroy").should be < position(rig, "xdg_toplevel.destroy")
      end
    end

    it "gives way to another menu of the same parent" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        first = menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        second = menu(rig, rig.windows[0])
        rig.mock.wait("xdg_surface.get_popup", 2)
        first.closed?.should be_true
        second.closed?.should be_false
        dismissed(rig).should eq([2])
        position(rig, "xdg_popup.destroy").should be < rig.mock.requests.rindex! { |r| r.name == "xdg_surface.get_popup" }
      end
    end

    it "is dismissed by a press in another window, which still arrives" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        rig.log.clear
        press(rig, 50, index: 1)
        rig.kinds.last(2).should eq(%w[Dismissed ButtonPressed])
        rig.log.last[0].should eq(1)
      end
    end

    it "stays open when the press lands inside it" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        popup = menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        press(rig, 50, index: 2)
        rig.mock.settle
        popup.closed?.should be_false
      end
    end

    it "lets a dismissal handler close the pressed window" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        rig.log.clear
        rig.hook = ->(event : Event::Any) { rig.windows[1].close if event.is_a?(Event::Dismissed) }
        rig.enter_pointer(index: 1)
        rig.pointer(3, 50, 0, LEFT, 1)
        rig.pointer(5)
        rig.mock.wait("xdg_toplevel.destroy")
        rig.mock.settle
        rig.kinds.should_not contain("ButtonPressed")
        rig.windows[0].closed?.should be_false
      end
    end
  end

  describe "a tooltip" do
    it "takes no grab and no input" do
      with_rig(POINTER) do |rig|
        rig.show
        press(rig)
        tooltip(rig, rig.windows[0])
        rig.mock.wait("wl_surface.commit", 3)
        rig.mock.settle
        rig.mock.names.should_not contain("xdg_popup.grab")
        region = rig.created("wl_compositor.create_region")
        rig.mock.requests.any? { |r| r.name == "wl_surface.set_input_region" && r.id == rig.surface(2) && r.args == [region] }.should be_true
      end
    end
  end

  describe "staying on screen" do
    it "flips and slides on both axes unless told exactly how" do
      with_rig(POINTER) do |rig|
        rig.show
        parent = rig.windows[0]
        exact = WindowUtil::Window::Adjustment::SlideX | WindowUtil::Window::Adjustment::ResizeY
        name = "xdg_positioner.set_constraint_adjustment"
        rig.open(Role::Popup.new(parent, Placement.at(1, 2)))
        rig.mock.wait(name).args.should eq([15])
        rig.open(Role::Popup.new(parent, Placement.new({1, 2, 3, 4}, flip: false)))
        rig.mock.wait(name, 2).args.should eq([3])
        rig.open(Role::Popup.new(parent, Placement.new({1, 2, 3, 4}, adjust: exact)))
        rig.mock.wait(name, 3).args.should eq([33])
        Placement.new({1, 2, 3, 4}, adjust: exact).shifted(5, 5).adjust.should eq(exact)
      end
    end
  end

  describe "moving and resizing" do
    it "waits for the first configure, then repositions" do
      with_rig(POINTER) do |rig|
        rig.show
        popup = menu(rig, rig.windows[0])
        popup.placement = Placement.at(70, 80)
        rig.mock.settle
        rig.mock.names.should_not contain("xdg_popup.reposition")
        rig.show_popup(0, 2)
        rig.mock.wait("xdg_popup.reposition")
        rig.mock.requests.select(&.name.==("xdg_positioner.set_anchor_rect")).last.args[0, 2].should eq([70, 80])
        popup.resize(320, 240)
        rig.mock.wait("xdg_popup.reposition", 2)
        rig.mock.requests.select(&.name.==("xdg_positioner.set_size")).last.args.should eq([320, 240])
      end
    end

    it "resizes in place when the compositor cannot reposition" do
      with_rig(POINTER, MockCompositor::INPUT.merge({"xdg_wm_base" => 2_u32})) do |rig|
        rig.show
        popup = menu(rig, rig.windows[0])
        rig.show_popup(0, 2)
        resized = nil
        popup.on_event { |event| resized = {event.width, event.height} if event.is_a?(Event::Resized) }
        popup.resize(320, 240)
        rig.mock.settle
        resized.should eq({320, 240})
        rig.mock.names.should_not contain("xdg_popup.reposition")
      end
    end
  end

  describe "its parent" do
    it "must be on screen" do
      with_rig(POINTER) do |rig|
        expect_raises(InvalidParent, "not on screen yet") { menu(rig, rig.windows[0]) }
        rig.mock.settle
        rig.mock.names.count("wl_compositor.create_surface").should eq(2)
      end
    end

    it "must be open" do
      with_rig(POINTER) do |rig|
        rig.show
        rig.windows[0].close
        expect_raises(InvalidParent, "closed") { menu(rig, rig.windows[0]) }
      end
    end

    it "must belong to the same app" do
      with_rig(POINTER) do |rig|
        with_rig(POINTER) do |other|
          other.show
          expect_raises(InvalidParent, "another app") { menu(rig, other.windows[0]) }
        end
      end
    end

    it "must be a menu when it is a popup" do
      with_rig(POINTER) do |rig|
        rig.show
        tip = tooltip(rig, rig.windows[0])
        rig.show_popup(0, 2)
        expect_raises(InvalidParent, "not a menu") { menu(rig, tip) }
      end
    end
  end
end

describe WindowUtil::Window::Role::Dialog do
  it "is modal to its parent and goes before it" do
    with_rig(POINTER, DIALOGS) do |rig|
      dialog = rig.open(Role::Dialog.new(rig.windows[0], "Save?"))
      rig.mock.wait("xdg_dialog_v1.set_modal")
      parent = rig.mock.wait("xdg_toplevel.set_parent")
      parent.id.should eq(rig.created("xdg_surface.get_toplevel", 2))
      parent.args.should eq([rig.created("xdg_surface.get_toplevel", 0)])
      rig.windows[0].close
      rig.mock.wait("xdg_toplevel.destroy", 2)
      dialog.closed?.should be_true
      position(rig, "xdg_dialog_v1.destroy").should be < position(rig, "xdg_toplevel.destroy")
      rig.mock.wait("xdg_toplevel.destroy").id.should eq(parent.id)
    end
  end

  it "is not modal when told so" do
    with_rig(POINTER, DIALOGS) do |rig|
      rig.open(Role::Dialog.new(rig.windows[0], modal: false))
      rig.mock.wait("xdg_toplevel.set_parent")
      rig.mock.settle
      rig.mock.names.should_not contain("xdg_dialog_v1.set_modal")
    end
  end

  it "keeps its parent when the compositor has no dialogs" do
    with_rig(POINTER) do |rig|
      rig.open(Role::Dialog.new(rig.windows[0]))
      rig.mock.wait("xdg_toplevel.set_parent").args.should eq([rig.created("xdg_surface.get_toplevel", 0)])
    end
  end

  it "opened from a menu belongs to the menu's window" do
    with_rig(POINTER) do |rig|
      rig.show
      popup = menu(rig, rig.windows[0])
      rig.show_popup(0, 2)
      dialog = rig.open(Role::Dialog.new(popup))
      rig.mock.wait("xdg_toplevel.set_parent").args.should eq([rig.created("xdg_surface.get_toplevel", 0)])
      popup.close
      dialog.closed?.should be_false
    end
  end
  it "changes the app id, parent and modality of an open window" do
    with_rig(POINTER, DIALOGS) do |rig|
      first, second = rig.windows
      toplevels = [0, 1].map { |index| rig.created("xdg_surface.get_toplevel", index) }
      second.app_id = "org.example.Tool"
      rig.mock.wait("xdg_toplevel.set_app_id").id.should eq(toplevels[1])

      second.parent = first
      second.parent.should be(first)
      request = rig.mock.wait("xdg_toplevel.set_parent")
      request.id.should eq(toplevels[1])
      request.args.should eq([toplevels[0]])
      second.modal = true
      rig.mock.wait("xdg_dialog_v1.set_modal")
      second.modal = false
      rig.mock.wait("xdg_dialog_v1.unset_modal")
      expect_raises(InvalidParent, "already stays above") { first.parent = second }
      expect_raises(InvalidParent, "already stays above") { first.parent = first }

      second.parent = nil
      rig.mock.wait("xdg_toplevel.set_parent", 2).args.should eq([0_u32])
      second.parent = first
      first.close
      second.closed?.should be_false
      second.parent.should be_nil
      expect_raises(InvalidParent, "closed") { second.parent = first }
    end
  end

  it "opens a toplevel above another window that outlives it" do
    with_rig(POINTER, DIALOGS) do |rig|
      first = rig.windows[0]
      child = rig.open(Role::Toplevel.new("Child", above: first))
      child.parent.should be(first)
      request = rig.mock.wait("xdg_toplevel.set_parent")
      request.id.should eq(rig.created("xdg_surface.get_toplevel", 2))
      request.args.should eq([rig.created("xdg_surface.get_toplevel", 0)])
      surface = rig.created("wl_compositor.create_surface", 2)
      rig.mock.wait_until("the first commit") { rig.mock.requests.any? { |sent| sent.name == "wl_surface.commit" && sent.id == surface } }
      names = rig.mock.requests
      parented = names.index!(&.name.==("xdg_toplevel.set_parent"))
      committed = names.index! { |sent| sent.name == "wl_surface.commit" && sent.id == surface }
      parented.should be < committed

      first.close
      child.closed?.should be_false
      child.parent.should be_nil
    end
  end

  it "refuses to open a toplevel above a closed window" do
    with_rig(POINTER, DIALOGS) do |rig|
      first = rig.windows[0]
      first.close
      before = rig.mock.requests.count(&.name.==("wl_compositor.create_surface"))
      expect_raises(InvalidParent, "closed") { rig.app.window(Role::Toplevel.new(above: first)) }
      rig.mock.settle
      rig.mock.requests.count(&.name.==("wl_compositor.create_surface")).should eq before
    end
  end
end
