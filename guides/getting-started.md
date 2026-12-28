---
title: Getting started
description: Install the shard, open a first window, and run the event loop.
tags: [installation, window, event-loop]
---

# Getting started

## Install

Add the shard to `shard.yml` and run `shards install`:

```yaml
dependencies:
  windowutil:
    github: asekii-org/windowutil
    version: "~> 0.1"
```

You need Crystal 1.22.3 or newer. Two libraries are loaded when the program runs, not when it is linked:

- `libwayland-client.so.0`: required.
- `libxkbcommon.so.0`: needed for key names, typed text and key repeat. Without it, key events carry only the hardware `code`.

### Static builds

A program built with `crystal build --static` cannot load libraries, so they are linked in. The build then needs `pkg-config` and the static libraries. On Alpine:

```sh
apk add pkgconf wayland-dev wayland-static libffi-dev libxkbcommon-dev libxkbcommon-static zlib-static
```

## First window

```crystal
require "windowutil"

alias Window = WindowUtil::Window

app = Window::App.new
window = app.window(
  Window::Role::Toplevel.new("Hello", "org.example.hello"),
  size: {480, 320},
  style: Window::Style.new(background: 0x1e1e2eb0, radius: 12, shadow: Window::Shadow.new, blur: true)
)

window.on_draw do |canvas|
  canvas.fill_rect(40, 40, 120, 60, Window::Color.new(0xff8800ff))
end

window.on_event do |event|
  case event
  when Window::Event::KeyPressed
    window.close if event.key.escape?
  when Window::Event::ButtonPressed
    window.begin_move if event.button.left?
  end
end

app.run
app.close
```

This opens a translucent, blurred window with a shadow. Drag it with the left button, close it with Escape.

There is no title bar. The window is only its content, so moving, resizing and closing are up to you: see [Input](input.md#move-and-resize).

## The loop

- `App#run` handles events and draws until every window is closed or `App#stop` is called.
- Windows redraw when they appear, resize or change scale. Call `Window#redraw` when your own data changes.
- Handlers run on the loop. A slow handler freezes all windows, so put slow work in a fiber and call `redraw` from it.
- An app belongs to one thread. Other fibers on that thread may call `Window#redraw` and `App#stop`.

```crystal
spawn do
  loop do
    sleep 1.second
    break if window.closed?
    window.redraw
  end
end
```

### Other file descriptors

`App#watch` calls a block on the loop whenever a socket, pipe or other descriptor is ready:

```crystal
reader, writer = IO.pipe
app.watch(reader.fd) do |ready|
  if ready.read?
    reader.read(Bytes.new(4096))
    window.redraw
  else
    app.unwatch(reader.fd)
  end
end
```

- The block runs again on the next turn while the descriptor stays ready, so read what there is.
- Unwatch on `Ready::Hangup`, and before you close the descriptor.
- Pass `Ready::Write` to learn when there is room to write.

### Your own main loop

`App#step` runs one turn and waits at most as long as you say. It returns false once `run` would have returned:

```crystal
while app.step(16.milliseconds)
  # Advance a simulation, poll a library, ...
end
```

`step` returns false once the last window is closed. Pass `idle: true` to go on without windows until `stop`.

A loop that waits on the connection itself also has to wake up at `app.deadline`, when a key repeat or a cursor frame is due, or while clipboard or drag content is on its way.

## Closing

- `Window#close` closes the window and every window opened from it.
- `Window#on_close` runs when the user or compositor asks to close, and when a popup or panel is dismissed. Return false to keep the window open. It does not run for `Window#close`.
- `App#close` closes everything and disconnects. Call it once `run` returns.

```crystal
unsaved = true
window.on_close { !unsaved }
```

## Missing features

Compositors differ. This is what happens when one lacks a protocol:

| Feature                                                    | Without support                              |
|------------------------------------------------------------|----------------------------------------------|
| shadow, blur, icon                                         | left out silently                            |
| cursor shape                                               | drawn from the cursor theme                  |
| touch, gestures, tablet, relative motion                   | no events                                    |
| clipboard, drag                                            | the methods return false                     |
| panel, subsurface, lock screen, pointer lock, input method | raises `WindowUtil::Window::MissingProtocol` |

`MissingProtocol#interface_name` names the missing protocol.
