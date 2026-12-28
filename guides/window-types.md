---
title: Window types
description: Open toplevels, dialogs, popups, layer surfaces, subsurfaces and lock screens.
tags: [windows, popup, layer-shell, lock-screen]
---

# Window types

Every window is a `WindowUtil::Window`. The role passed to `App#window` decides what kind it is; drawing, styling and input work the same for all.

| Role               | Use                                |
|--------------------|------------------------------------|
| `Role::Toplevel`   | normal application window          |
| `Role::Dialog`     | window that belongs to another one |
| `Role::Popup`      | menu, tooltip, dropdown            |
| `Role::Layer`      | panel, dock, overlay, wallpaper    |
| `Role::Subsurface` | area fixed inside another window   |
| `App#lock`         | lock screen                        |

Sizes and positions are logical units, not pixels. See [Scale](drawing.md#scale).

## Toplevel

```crystal
main = app.window(
  Window::Role::Toplevel.new("Editor", "org.example.editor", min_size: {320, 200}),
  size: {800, 600}
)
main.title = "Editor: notes.txt"
main.icon = WindowUtil::Window::Icon.new("accessories-text-editor")
main.maximized = true
```

Also available: `fullscreen=`, `minimize`, `resize`, `min_size=` and `max_size=`. `fullscreen=` takes true, false or a screen from `App#outputs`. The compositor has the last word on size and state; read `width`, `height` and `states`, or handle `Event::Resized` and `Event::StatesChanged`.

A toplevel can change what it is while open:

- `app_id=` changes the application id.
- `parent=` keeps it above another window, and `modal=` asks the compositor to
  block input to that window. Closing the parent leaves it open. To open a
  window above another from the start, pass `above:` to `Role::Toplevel`.
- `decorated=` asks the compositor for a title bar and border. The compositor
  decides: `decorated?` and `Event::DecorationChanged` tell the outcome. A
  decorated window has square corners and no shadow of its own.

If you draw your own title bar, `capabilities` tells which buttons make sense:

```crystal
if window.capabilities.maximize?
  # draw the maximize button
end
```

`outputs` lists the screens the window is on, each with its name, position, `logical_size`, mode in physical pixels, `refresh_rate`, make and model. `Event::CapabilitiesChanged` and `Event::OutputsChanged` report changes to either.

### Focus and attention

A launcher hands the focus to the program it starts with an activation token:

```crystal
window.activation_token("org.kde.dolphin") do |token|
  Process.new("dolphin", env: {"XDG_ACTIVATION_TOKEN" => token})
end
```

Request the token while handling a click or key press, or the compositor may ignore it. The token is `nil` when the compositor offers none; the program can still start, just without the focus. `App#run` waits for the block even if the last window has closed.

The other side needs no code: `App` takes `XDG_ACTIVATION_TOKEN` from its environment and activates the first toplevel with it. For a token that arrives another way, such as over D-Bus, call `window.activate(token)`.

`window.request_attention` asks the user to look at the window, usually with a highlight in the taskbar. The compositor decides what happens: KWin gives the window the focus instead, unless its focus stealing prevention is set to the strictest level.

## Dialog

```crystal
dialog = app.window(Window::Role::Dialog.new(window, "Save changes?"), size: {360, 160})
```

Dialogs are modal by default, which asks the compositor to block input to the parent. Pass `modal: false` for a tool window.

## Menu and tooltip

A popup is placed relative to a rectangle in its parent:

```crystal
menu = app.window(
  Window::Role::Popup.menu(window, Window::Placement.below(20, 20, 80, 30, gap: 4)),
  size: {200, 240},
  style: Window::Style.new(background: 0x26263af0, radius: 8, shadow: Window::Shadow.new)
)

menu.on_event do |event|
  case event
  when Window::Event::ButtonPressed then menu.close
  when Window::Event::Dismissed     then puts "menu gone"
  end
end
```

| Placement                               | Puts the popup                    |
|-----------------------------------------|-----------------------------------|
| `Placement.at(x, y)`                    | at a point, for context menus     |
| `Placement.below(x, y, width, height)`  | under a button                    |
| `Placement.beside(x, y, width, height)` | next to a menu item, for submenus |

Popups flip or slide to stay on screen. For full control, use `Placement.new` with `anchor`, `gravity`, `offset`, `flip` and `slide`, or `adjust` to choose per axis.

- The parent must already be on screen, otherwise `InvalidParent` is raised. Opening popups from an event handler is always safe.
- Menus take the keyboard and close when the user clicks elsewhere. Open them in response to a press or key.
- A click on your own window closes the menu *and* reaches the window. A button that toggles a menu gets `Dismissed` first, then `ButtonPressed`.
- `Role::Popup.tooltip` takes no input at all.
- `menu.position` tells where the compositor put the popup, relative to its parent.
- To close a dismissed menu yourself, return false from `menu.on_close` and call `menu.close` later.
- Open a submenu with the menu as its parent.

## Panel

```crystal
panel = app.window(
  Window::Role::Layer.new(
    anchors: Window::Sides::Left | Window::Sides::Right | Window::Sides::Top,
    exclusive: 40,
    namespace: "panel"
  ),
  size: {1, 40}
)
```

- `anchors` attaches the panel to screen edges. Between two opposite edges it stretches, and the size given for that direction is ignored.
- `exclusive` keeps that much space free of other windows.
- The first argument is the level: `Background`, `Bottom`, `Top` or `Overlay`.
- `margins` is `{left, right, top, bottom}`.
- `keyboard` is `None` by default, so the panel never takes focus.
- `output` picks a screen from `App#outputs`; nil lets the compositor choose.

Change everything but `output` and `namespace` later with `adjust_layer`, and take the panel off the screen with `hide` and `show`:

```crystal
panel.adjust_layer(level: :overlay, exclusive: 0)
panel.hide
panel.show
```

`hide` closes the panel's popups. `adjust_layer` returns false when the compositor cannot change the level of an open panel.

Needs `zwlr_layer_shell_v1`. GNOME does not offer it.

## Subsurface

```crystal
video = app.window(Window::Role::Subsurface.new(window, 20, 60), size: {320, 180})
video.move(40, 60)
video.place_below(window)
```

It moves with its parent and draws on its own schedule. Pass `sync: true` to show its frames together with the parent's instead. `video.sync=` changes it later. `place_above` and `place_below` restack it against its parent or a sibling; `hide` and `show` work as for panels. Keyboard focus normally stays with the parent. KWin does not blur behind subsurfaces.

## Lock screen

```crystal
lock = app.lock do |screen, session|
  screen.on_event do |event|
    session.unlock if event.is_a?(Window::Event::KeyPressed) && event.key.return?
  end
end
lock.on_finish { app.stop }
```

The block runs once for every screen, including screens plugged in later. Without a block, `app.lock` opens no windows: call `lock.cover(output)` for each of `app.outputs` yourself. The compositor hides screens that have none. `on_lock` runs when the session is locked, `on_finish` when the lock has ended.

**Only `Lock#unlock` ends the lock.** If the program exits or crashes first, the session stays locked. That is what keeps a lock screen secure, so test in a nested compositor and keep a second terminal (Ctrl+Alt+F3) at hand. The example above unlocks on Return without a password; a real one must check it.

Needs `ext_session_lock_manager_v1`; `app.can_lock?` tells whether the compositor has it.
