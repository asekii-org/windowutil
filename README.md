# windowutil

Wayland windows for Crystal: toplevels, popups, layer surfaces and session
locks with software drawing, keyboard, pointer, touch and tablet input,
clipboard and drag-and-drop. It has no shard dependencies: the Wayland client
runtime and protocol bindings are included, as `WindowUtil::Wayland`.

The [guides](guides/README.md) cover windows, drawing, input and the clipboard
step by step.

## Install

```yaml
dependencies:
  windowutil:
    github: asekii-org/windowutil
    version: "~> 0.2"
```

`libwayland-client.so.0` is required when the program runs, `libxkbcommon.so.0`
only for keyboard input. For programs without shared libraries, see
[static builds](guides/getting-started.md#static-builds).

## Window

`require "windowutil"` adds an undecorated window with a translucent background, rounded corners, shadow, background blur and fractional scaling.

```crystal
require "windowutil"

app = WindowUtil::Window::App.new
window = app.window(
  WindowUtil::Window::Role::Toplevel.new("Demo", "org.example.demo"),
  size: {800, 500},
  style: WindowUtil::Window::Style.new(
    background: 0x1e1e2eb0,
    radius: 12,
    shadow: WindowUtil::Window::Shadow.new,
    blur: true))

window.on_draw do |canvas|
  canvas.fill_rect(40, 40, 120, 60, WindowUtil::Window::Color.new(0xff8800ff))
end
window.on_event { |event| p event }

app.run
app.close
```

Colors are `0xRRGGBBAA`. Sizes and positions are logical units; the canvas maps them to physical pixels.

The shadow needs `wl_subcompositor` and `wp_viewporter`, the blur `ext_background_effect_manager_v1` or KDE's older `org_kde_kwin_blur_manager`. Without them the window appears without the effect. Maximized and fullscreen windows have no shadow and square corners; tiled windows lose both on the tiled edges.

Pointer, keyboard and touch input of every seat arrives in `on_event`:

```crystal
window.cursor = WindowUtil::Window::Cursor::Text

window.on_event do |event|
  case event
  when WindowUtil::Window::Event::KeyPressed
    app.stop if event.key.escape?
    print event.text if event.text
  when WindowUtil::Window::Event::ButtonPressed
    window.begin_move if event.button.left?
  when WindowUtil::Window::Event::Scrolled
    p event.dy
  end
end
```

The window has no title bar, so start moves, resizes and the window menu from a press with `begin_move`, `begin_resize` and `show_menu`. The compositor then takes over the pointer, and the release may never arrive. Key text and repeat need `libxkbcommon.so.0`; without it key events carry only their `code`. Without `wp_cursor_shape_manager_v1`, cursor shapes need `libwayland-cursor`; a `CursorImage` needs neither.

Games and 3D views can hold the pointer. `RelativeMotion` events carry its movement, also while it is locked in place:

```crystal
window.pointer_mode = WindowUtil::Window::PointerMode::Locked # or Confined, Free
```

The compositor decides when the hold is in force and reports it with `PointerModeChanged`. This needs `zwp_pointer_constraints_v1`; without it `pointer_mode=` raises `MissingProtocol`. Touchpad swipes, pinches and holds arrive as `SwipeStarted`, `PinchMoved`, `HoldEnded` and so on.

Drawing tablets report `TabletMoved`, `TabletPressed` and similar events with the tool, its pressure, tilt and other axes, and `PadButtonPressed`, `PadRingMoved` and so on for the controls on the tablet itself. A program that handles tablet events gets no pointer events from a pen. To have the compositor treat pens as a pointer where it can, open the app with `WindowUtil::Window::App.new(tablets: false)`.

Input methods, used for Chinese, Japanese, emoji and on-screen keyboards, work once the window says where its text field is:

```crystal
window.text_input = WindowUtil::Window::TextInput.new(20, 40, 1, 18, text: text, cursor: cursor)
```

The rectangle is the text cursor in the window, and `cursor` a byte offset into `text`. Set it again whenever either changes, and to nil when no field has the focus. `PreeditChanged` carries unfinished text to show at the cursor, `TextDeleted` the bytes to remove around it, and `TextCommitted` the text to insert. Keys the input method does not use still arrive as `KeyPressed` with their text. This needs `zwp_text_input_manager_v3`; without it `text_input=` raises `MissingProtocol`.

Every seat has a `clipboard` and a `primary_selection` with the same methods:

```crystal
window.on_event do |event|
  case event
  when WindowUtil::Window::Event::KeyPressed
    event.seat.clipboard.copy("héllo") if event.key.c? && event.modifiers.ctrl?
  when WindowUtil::Window::Event::FocusGained
    event.seat.clipboard.read_text { |text| puts text }
  end
end
```

`read` and `read_text` return at once and call the block later on the app's loop, with nil when the transfer failed. Copying needs an earlier press or key and returns false without one, or when the compositor lacks `wl_data_device_manager` (`zwp_primary_selection_device_manager_v1` for the primary selection). There is no event for a changed clipboard; look at it on `FocusGained`. Copied content is gone when the app exits, unless a clipboard manager keeps it.

`begin_drag` starts a drag from a held press. A window refuses drags until it accepts them on `DragEntered`:

```crystal
window.on_event do |event|
  case event
  when WindowUtil::Window::Event::ButtonPressed
    payload = WindowUtil::Window::Payload.text("héllo")
    payload.add("image/png") { File.read("picture.png") }
    window.begin_drag(payload)
  when WindowUtil::Window::Event::DragEntered
    event.drag.accept_text
  when WindowUtil::Window::Event::Dropped
    event.drag.read_text { |text| puts text }
  when WindowUtil::Window::Event::DragFinished
    puts event.action
  end
end
```

Start reading inside the `Dropped` handler; the drop is settled once it returns. After `begin_drag(payload, WindowUtil::Window::DragActions::Move)`, delete the original only when `DragFinished` reports `Move`.

A payload block runs only when another program asks for that type. Pass `width:`, `height:` and a canvas block to `begin_drag` to draw a picture under the pointer.

Dialogs, menus and tooltips are windows with another role, opened from a parent window:

```crystal
app.window(WindowUtil::Window::Role::Dialog.new(window, "Settings"), size: {400, 300})

placement = WindowUtil::Window::Placement.below(20, 20, 100, 30, gap: 4)
menu = app.window(WindowUtil::Window::Role::Popup.menu(window, placement), size: {180, 240})
menu.on_event do |event|
  puts "closed" if event.is_a?(WindowUtil::Window::Event::Dismissed)
end

tooltip = WindowUtil::Window::Placement.at(200, 60)
app.window(WindowUtil::Window::Role::Popup.tooltip(window, tooltip), size: {150, 30})
```

A placement is relative to the parent, and the compositor flips or slides the popup to keep it on screen. Open popups once the parent is on screen, for example from one of its events; earlier raises `InvalidParent`. Closing a window closes the windows opened from it.

A press outside a menu dismisses it together with its submenus, and still reaches the window under the pointer. A button that toggles a menu therefore sees `Dismissed` before its own `ButtonPressed`. The compositor may dismiss tooltips as well.

Panels, docks and overlays use `Role::Layer`, and `Role::Subsurface` embeds a window in another:

```crystal
alias Sides = WindowUtil::Window::Sides

app.window(
  WindowUtil::Window::Role::Layer.new(anchors: Sides::Left | Sides::Right | Sides::Top, exclusive: 40),
  size: {0, 40})

child = app.window(WindowUtil::Window::Role::Subsurface.new(window, 20, 60), size: {200, 100})
child.move(40, 80)
```

A layer window stretches along an axis when it is anchored to both of its sides, and it has no shadow and square corners on the edges it touches. `Role::Layer` needs `zwlr_layer_shell_v1`. Its `output` picks a monitor from `app.outputs`. Subsurfaces leave keyboard focus with the parent, and KWin does not blur behind them.

`App#lock` locks the session with one window per monitor, including monitors connected later. It needs `ext_session_lock_manager_v1`:

```crystal
lock = app.lock do |window, lock|
  window.on_event do |event|
    lock.unlock if event.is_a?(WindowUtil::Window::Event::KeyPressed) && event.key.return?
  end
end
lock.on_finish { app.stop }
```

Only `unlock` ends the lock. If the program closes or crashes without it, the session stays locked.

`window.redraw` repaints the whole window; `window.redraw(x, y, width, height)` repaints only that area, which saves work in large windows.

To render with Vulkan or EGL, use `on_render` in place of `on_draw`, and create the surface from `app.display_ptr` and `window.surface_ptr`. The block must present before it returns, and it paints the premultiplied background and the corners itself: `RenderFrame` carries the pixel size, the corner radii to use and the damaged areas. Use swap interval 0 (mailbox on Vulkan), because the app already paces frames and a blocking swap stalls its event loop. Release GPU objects before closing the window.

## Test

```sh
make spec
```

The specs run against a mock compositor, so they need no running Wayland session.

## License

MIT. The bindings in `src/windowutil/wayland/protocol` are generated from
protocol files with their own notices, one of them LGPL-2.1-or-later (KDE blur):
see [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).
