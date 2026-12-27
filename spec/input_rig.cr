require "./window_helper"

alias Event = WindowUtil::Window::Event

LEFT  = 0x110_u32
RIGHT = 0x111_u32

POINTER  = 1_u32
KEYBOARD = 2_u32
TOUCH    = 4_u32

def keymap(symbols : String, virtual : String = "") : String
  <<-XKB
    xkb_keymap {
      xkb_keycodes { minimum = 8; maximum = 255; <ESC> = 9; <KEY> = 38; <LFSH> = 50; };
      xkb_types { #{virtual}
        type "ONE_LEVEL" { modifiers = none; level_name[1] = "Any"; };
        type "TWO_LEVEL" { modifiers = Shift; map[Shift] = 2; level_name[1] = "Base"; level_name[2] = "Shift"; };
      };
      xkb_compatibility { interpret.repeat = False; };
      xkb_symbols {
        key <ESC> { [Escape] };
        key <KEY> { type = "TWO_LEVEL", [#{symbols}] };
        key <LFSH> { repeat = No, [Shift_L] };
        modifier_map Shift { <LFSH> };
      };
    };
    XKB
end

# Two windows on a running app, and a compositor side to drive one seat.
class Rig
  getter app : WindowUtil::Window::App
  getter mock : MockCompositor
  getter windows : Array(WindowUtil::Window)
  # Input events in order of arrival, with the index of their window.
  getter log = [] of {Int32, Event::Any}
  # Runs after an event is logged.
  property hook : Proc(Event::Any, Nil)? = nil

  def initialize(@app, @mock)
    @windows = [] of WindowUtil::Window
    2.times { watch(@app.window(size: {400, 300})) }
  end

  # Opens a window with *role* whose events join the log.
  def open(role : WindowUtil::Window::Role::Any, size : {Int32, Int32} = {200, 100},
           style : WindowUtil::Window::Style = WindowUtil::Window::Style.new) : WindowUtil::Window
    watch(@app.window(role, size: size, style: style))
  end

  private def watch(window : WindowUtil::Window) : WindowUtil::Window
    index = @windows.size
    @windows << window
    window.on_event do |event|
      next if event.is_a?(Event::Resized | Event::StatesChanged | Event::ScaleChanged)
      @log << {index, event}
      @hook.try(&.call(event))
    end
    window
  end

  # Configures the toplevel at *index*, counting toplevels only.
  def show(index : Int32 = 0) : Nil
    @mock.send(created("xdg_surface.get_toplevel", index), 0, [0_u32, 0_u32, 0_u32])
    acknowledge(index)
  end

  # Configures the popup at *popup*, counting popups only, of the window at *index*.
  def show_popup(popup : Int32, index : Int32, width : Int32 = 200, height : Int32 = 100) : Nil
    @mock.send(created("xdg_surface.get_popup", popup), 0, [5_u32, 6_u32, width.to_u32, height.to_u32])
    acknowledge(index)
  end

  # Returns the id the *index*-th *request* created.
  def created(request : String, index : Int32 = 0) : UInt32
    @mock.wait(request, index + 1).args[0]
  end

  private def acknowledge(index : Int32) : Nil
    @mock.send(created("xdg_wm_base.get_xdg_surface", index), 0, [77_u32])
    @mock.wait_until("window #{index} to be configured") { @windows[index].configured? }
  end

  def events : Array(Event::Any)
    @log.map(&.[1])
  end

  def kinds : Array(String)
    events.map(&.class.name.split("::").last)
  end

  def surface(index : Int32 = 0) : UInt32
    @mock.requests.select(&.name.==("xdg_wm_base.get_xdg_surface"))[index].args[1]
  end

  def seat(capabilities : UInt32) : Nil
    @mock.send(@mock.object("wl_seat"), 0, [capabilities])
    @mock.wait("wl_seat.get_pointer") if capabilities.bits_set?(POINTER)
    @mock.wait("wl_seat.get_keyboard") if capabilities.bits_set?(KEYBOARD)
    @mock.wait("wl_seat.get_touch") if capabilities.bits_set?(TOUCH)
  end

  def pointer(opcode : Int32, *args) : Nil
    @mock.send(@mock.object("wl_pointer"), opcode, words(args))
  end

  def keyboard(opcode : Int32, *args) : Nil
    @mock.send(@mock.object("wl_keyboard"), opcode, words(args))
  end

  # Sends an event of the newest object of *interface*.
  def device(interface : String, opcode : Int, *args) : Nil
    @mock.send(@mock.object(interface), opcode, words(args))
  end

  # Sends an event of the object *id* that ends with the descriptor *file*.
  def hand(id : UInt32, opcode : Int32, file : IO::FileDescriptor, *args) : Nil
    @mock.send_file(id, opcode, words(args), file)
  end

  def touch(opcode : Int32, *args) : Nil
    @mock.send(@mock.object("wl_touch"), opcode, words(args))
  end

  def enter_pointer(serial : Int32 = 1, index : Int32 = 0) : Nil
    pointer(0, serial, surface(index), 10.0, 20.0)
    pointer(5)
  end

  # Focuses the first window with *held* keys down.
  def enter_keyboard(*held) : Nil
    keyboard(1, 1, surface, held.size * 4, *held)
  end

  def key(code : Int32, state : Int32) : Nil
    keyboard(3, 1, 0, code, state)
  end

  def load_keymap(symbols : String, virtual : String = "") : Nil
    file = File.tempfile("keymap") do |io|
      io << keymap(symbols, virtual)
      io.write_byte(0)
    end
    File.open(file.path) do |io|
      @mock.send_file(@mock.object("wl_keyboard"), 0, [1_u32, io.size.to_u32], io)
    end
  ensure
    file.try(&.delete)
  end

  def wait_events(count : Int32) : Nil
    @mock.wait_until("#{count} events, got #{kinds}") { @log.size >= count }
  end

  # Floats become 24.8 fixed-point words, strings a length and padded bytes.
  private def words(args) : Array(UInt32)
    words = [] of UInt32
    args.each do |arg|
      case arg
      when Nil     then words << 0_u32
      when Float64 then words << (arg * 256).to_i.to_u32!
      when String
        words << (arg.bytesize + 1).to_u32
        bytes = Bytes.new((arg.bytesize + 4) // 4 * 4)
        arg.to_slice.copy_to(bytes)
        bytes.unsafe_slice_of(UInt32).each { |word| words << word }
      else words << arg.to_u32!
      end
    end
    words
  end
end

def with_rig(capabilities : UInt32, input = MockCompositor::INPUT, &)
  with_app(MockCompositor::CORE.merge(MockCompositor::SCALING).merge(input)) do |app, mock|
    rig = Rig.new(app, mock)
    done = run_app(app)
    mock.wait("wl_surface.commit", 2)
    rig.seat(capabilities)
    yield rig
    app.stop
    finish_app(done)
  end
end
