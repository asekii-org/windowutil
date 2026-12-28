---
title: Clipboard and drag-and-drop
description: Copy and paste in several formats, receive drops, and start drags.
tags: [clipboard, drag-and-drop]
---

# Clipboard and drag-and-drop

## Copy and paste

The clipboard belongs to a seat, which every input event carries:

```crystal
window.on_event do |event|
  case event
  when Window::Event::KeyPressed
    next unless event.modifiers.ctrl?
    if event.key.c?
      event.seat.clipboard.copy("copied text")
    elsif event.key.v?
      event.seat.clipboard.read_text { |text| puts text || "nothing to paste" }
    end
  end
end
```

- Reading returns at once. The block runs later on the app's loop, with nil when the transfer failed.
- The methods return false when nothing was started: no matching content, no support, or, for `copy`, no earlier press, key or keyboard focus.
- There is no event for a changed clipboard. Check `text?` or `mime_types` on `FocusGained`.
- `copied` returns your own content until another program replaces it, so you can paste it without a transfer.
- Copied content disappears when your program exits, unless the desktop runs a clipboard manager.

`seat.primary_selection` has the same methods. It is the selection that a middle click pastes.

## Several formats

A `Payload` offers the same content in several formats. A block is called only when someone asks for that format:

```crystal
payload = Window::Payload.text("A picture")
payload.add("image/png") { File.read("picture.png") }

app.seats.each { |seat| seat.clipboard.copy(payload) }
```

Read another format with `read`:

```crystal
app.seats.each do |seat|
  seat.clipboard.read("image/png") { |bytes| puts bytes.try(&.size) }
end
```

Use `defer` when content takes time to produce. The block gets a request to answer at any later point, with `reply` or `fail`:

```crystal
payload = Window::Payload.new
payload.defer("image/png") do |request|
  request.reply(Bytes[1, 2, 3])
end
```

## Receive a drop

Drops are refused until you accept a format:

```crystal
window.on_event do |event|
  case event
  when Window::Event::DragEntered
    event.drag.accept("text/uri-list") || event.drag.accept_text
  when Window::Event::DragLeft
    puts "left"
  when Window::Event::Dropped
    if event.drag.accepted == "text/uri-list"
      event.drag.read("text/uri-list") { |bytes| puts String.new(bytes) if bytes }
    else
      event.drag.read_text { |text| puts text }
    end
  end
end
```

- Start reading inside the `Dropped` handler, or in the block of a read started there. Afterwards the offer is gone.
- A drop that is never read successfully is reported to the source as failed.
- To decide later, call `offer.hold` before the handler returns. The offer then stays readable until `offer.finish` or `offer.refuse`.
- `offer.accept(type, actions, preferred)` names the action you would like when several are allowed.
- To accept only part of the window, call `accept` or `refuse` on `DragMoved`.
- File managers send `text/uri-list`: one `file://` address per line, percent-encoded, lines ending in `\r\n`.

## Start a drag

Call `begin_drag` while a button is held, usually once the pointer has moved a little. The release of that button is not reported.

For example:

```crystal
window.on_event do |event|
  case event
  when Window::Event::ButtonPressed
    payload = Window::Payload.text("dragged text")
    window.begin_drag(payload, width: 80, height: 24) do |canvas|
      canvas.clear(Window::Color.new(0x89b4facc))
    end
  when Window::Event::DragFinished
    puts event.action
  end
end
```

The size and block draw the picture under the pointer; leave them out for none.

To let the user move content instead of copying it, pass `Window::DragActions::Copy | Window::DragActions::Move`. Delete the original only when `DragFinished` reports `Move`, never earlier: until then the other program may not have the data.

While the drag runs, the origin window receives `DragTargetChanged`, `DragActionChanged` and, when the button is released over a target, `DragReleased`. `DragFinished` still comes last.
