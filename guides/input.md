---
title: Input
description: Handle the keyboard, pointer, touch, gestures, tablets and input methods.
tags: [input, keyboard, pointer, touch, tablet]
---

# Input

All input reaches the window it belongs to through one handler:

```crystal
window.on_event do |event|
  case event
  when Window::Event::KeyPressed    then puts event.key
  when Window::Event::ButtonPressed then puts "#{event.button} at #{event.x}, #{event.y}"
  when Window::Event::Scrolled      then puts event.dy
  end
end
```

To handle a whole group, match its alias: `Event::Pointer`, `Keyboard`, `Touch`, `Gesture`, `Tablet`, `Pad`, `Text` or `Drag`.

Input events carry the `seat` they came from: one user's set of keyboard, pointer and so on. Positions are logical units from the window's top left corner. Times are milliseconds and only useful for comparing.

## Keyboard

```crystal
window.on_event do |event|
  case event
  when Window::Event::KeyPressed
    if event.key.s? && event.modifiers.ctrl?
      puts "save"
    elsif text = event.text
      print text
    end
  end
end
```

- `key` is for shortcuts. Letters are always the plain letter, with or without Shift.
- `text` is for typing. It follows the layout and dead keys, and is nil when the key types nothing.
- `repeated` is true while a key is held.
- `code` is the physical key. Use it to track held keys, because `key` can differ between press and release.
- `base_keysym` is the keysym without Shift or other levels. Use it for shortcuts such as Shift+1.
- After `FocusLost`, held keys send no release. Forget them there.

## Pointer

`PointerEntered`, `PointerMoved`, `PointerLeft`, `ButtonPressed`, `ButtonReleased` and `Scrolled`.

`Scrolled#dx` and `dy` are distances. `steps_x` and `steps_y` count wheel notches, in fractions on high-resolution wheels. `source` tells a wheel from a touchpad, and `stopped` marks the end of a touchpad scroll, where kinetic scrolling starts.

`ButtonPressed#clicks` is 2 for a double click and 3 for a triple click. `app.double_click_time` sets how quickly the presses must follow each other.

Set the cursor with `cursor=`; nil hides it:

```crystal
window.cursor = Window::Cursor::Text
```

Shapes come from the user's cursor theme. Where the compositor can't draw them,
the library loads the theme itself through `libwayland-cursor`, using
`XCURSOR_THEME` and `XCURSOR_SIZE`. Without a theme, every shape is a plain arrow.

Or draw your own. The size and the hotspot, the point that clicks, are in logical pixels, and the block runs again when the scale changes:

```crystal
white = Window::Color.new(0xffffffff)

window.cursor = Window::CursorImage.new(16, 16, hotspot_x: 8, hotspot_y: 8) do |canvas|
  canvas.fill_rect(7, 0, 2, 16, white)
  canvas.fill_rect(0, 7, 16, 2, white)
end
```

### Move and resize

Without a title bar, the content starts these actions. Call them while handling a press:

```crystal
window.on_event do |event|
  case event
  when Window::Event::ButtonPressed
    if event.button.right?
      window.show_menu(event.x, event.y)
    elsif event.x > window.width - 12 && event.y > window.height - 12
      window.begin_resize(Window::ResizeEdge::BottomRight)
    elsif event.y < 32
      window.begin_move
    end
  end
end
```

They return false when no press allows it or the window is not a toplevel or dialog. The compositor takes over the pointer, so the matching `ButtonReleased` may never arrive.

### Pointer lock

For games and 3D views:

```crystal
window.pointer_mode = Window::PointerMode::Locked

window.on_event do |event|
  case event
  when Window::Event::RelativeMotion     then puts "#{event.dx}, #{event.dy}"
  when Window::Event::PointerModeChanged then puts event.mode
  end
end
```

`Locked` holds the pointer still, `Confined` keeps it inside the window, `Free` ends both. The compositor decides when it takes effect, so rely on `PointerModeChanged`. `raw_dx` and `raw_dy` are without acceleration.

## Touch and gestures

- Touch: `TouchDown`, `TouchMoved` and `TouchUp`, with an `id` per finger. On `TouchCancelled`, drop all fingers without acting on them.
- Touchpad gestures: `Swipe…`, `Pinch…` and `Hold…`, each with a start and an end. Undo the effect when `cancelled` is true.
- `PinchMoved#scale` is relative to the start of the pinch. `rotation` is the change since the last event.

## Tablet

```crystal
window.on_event do |event|
  case event
  when Window::Event::TabletMoved
    puts "#{event.tool.kind} #{event.x}, #{event.y} pressure #{event.axes.pressure}"
  end
end
```

`tool.features` says which axes the pen has. Buttons, rings, strips and dials on the tablet itself send `Pad…` events.

Handling tablets stops the compositor from sending pointer events for pens. If your program only knows the pointer, turn tablets off:

```crystal
app = Window::App.new(tablets: false)
```

Touch, gestures and tablet are tested against a mock compositor only, not on real devices.

## Input methods

Input methods are used for Chinese, Japanese and Korean, emoji pickers and on-screen keyboards. Turn them on while a text field has focus:

```crystal
text = "Hello"
window.text_input = Window::TextInput.new(20, 40, 1, 18, text: text, cursor: text.bytesize)

window.on_event do |event|
  case event
  when Window::Event::PreeditChanged then puts "composing #{event.text}"
  when Window::Event::TextDeleted    then puts "remove #{event.before} bytes before, #{event.after} after"
  when Window::Event::TextCommitted  then puts "insert #{event.text}"
  when Window::Event::KeyPressed     then puts "typed #{event.text}"
  end
end
```

- The rectangle is the text cursor. The input method puts its window next to it.
- `text` and `cursor` let it see the surrounding text. Offsets are bytes, not characters.
- Show the preedit at the cursor, but do not store it. Only `TextCommitted` is real input.
- Keep handling `KeyPressed#text`. Text arrives one way or the other, never both.
- Assign a new `TextInput` when the text or cursor changes, and nil when no field has the focus. When the focus moves to another field, assign nil in between, so that unfinished text is dropped.
- For passwords, pass `purpose: Window::TextPurpose::Password`.
