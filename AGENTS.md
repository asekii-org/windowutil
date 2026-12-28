# windowutil for agents

Wayland windows, drawing, input and clipboard for Crystal, on top of the `wayland` shard.

## Install and require

```yaml
dependencies:
  windowutil:
    github: asekii-org/windowutil
    version: "~> 0.1"
```

- `require "windowutil"` loads everything, including `wayland`.
- Every type is nested in `WindowUtil::Window`.
- libxkbcommon and libwayland-cursor are found at runtime; only libwayland-client is required.

## Layout

| Path                                                                           | Contents                                       |
|--------------------------------------------------------------------------------|------------------------------------------------|
| `src/windowutil.cr`                                                            | requires, in dependency order                  |
| `src/windowutil/app.cr`                                                        | `Window::App`: connection, globals, event loop |
| `src/windowutil/window.cr`, `shell.cr`, `lock.cr`                              | windows and their roles                        |
| `src/windowutil/canvas.cr`, `region.cr`, `shm_buffer.cr`                       | drawing and buffers                            |
| `src/windowutil/seat.cr`, `xkb.cr`, `gesture.cr`, `tablet.cr`, `text_input.cr` | input                                          |
| `src/windowutil/clipboard.cr`, `drag.cr`, `transfer.cr`                        | data exchange                                  |
| `spec/mock_compositor.cr`, `spec/input_rig.cr`                                 | the compositor the specs run against           |
| `guides/`                                                                      | user guides                                    |

## Rules

- Write names of the `wayland` shard as `Wayland::X`. `Window` defines its own `Event`, `Lock`, `Output`, `Seat`, `Region` and `Transfer`, and Crystal does not check methods nobody calls.
- Protocol bindings and connection code belong in `wayland`, not here.
- When behavior changes, update the README and the matching guide.
- Every guide starts with front matter: `title`, `description` and `tags`.

## Checks

```sh
make spec
make check
make docs
```

`shard.override.yml` (not in git) can point `wayland` at a local checkout.

The code was split from `wayland` 0.9, where it was `Wayland::Window`.
