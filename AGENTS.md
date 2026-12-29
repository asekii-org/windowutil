# windowutil for agents

Wayland windows, drawing, input and clipboard for Crystal, with its own copy of the `wayland` shard.

## Install and require

```yaml
dependencies:
  windowutil:
    github: asekii-org/windowutil
    version: "~> 0.2"
```

- `require "windowutil"` loads everything, including `WindowUtil::Wayland`, the protocol layer. fenestra uses it too.
- Every other type is nested in `WindowUtil::Window`.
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

- Write names of the protocol layer as `Wayland::X` (`WindowUtil::Wayland::X` in specs). `Window` defines its own `Event`, `Lock`, `Output`, `Seat`, `Region` and `Transfer`, and Crystal does not check methods nobody calls.
- `src/windowutil/wayland.cr`, `src/windowutil/wayland/`, `THIRD_PARTY_NOTICES` and `LICENSES/` are written by `tools/vendor.cr` of the [wayland](https://gitlab.com/shpeckman/wayland) repository from `wayland.yml`. Never edit them: fix the runtime there, or add an interface to `wayland.yml`, then run `crystal run tools/vendor.cr -- PATH/TO/windowutil/wayland.yml` in that repository.
- When behavior changes, update the README and the matching guide.
- Every guide starts with front matter: `title`, `description` and `tags`.

## Checks

```sh
make spec
make check
make docs
```

The code was split from `wayland` 0.9, where it was `Wayland::Window`.
