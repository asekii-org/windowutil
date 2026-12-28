---
title: Guides
description: What each guide covers, and the alias their examples assume.
tags: [overview]
---

# Guides

| Guide                                                | Covers                                                    |
|------------------------------------------------------|-----------------------------------------------------------|
| [Getting started](getting-started.md)                | installing, static builds, a first window, the event loop |
| [Window types](window-types.md)                      | toplevels, popups, layer surfaces, session locks          |
| [Drawing](drawing.md)                                | canvases, scale, partial redraws                          |
| [Input](input.md)                                    | keyboard, pointer, touch, tablets, text input             |
| [Clipboard and drag-and-drop](clipboard-and-drag.md) | copying, pasting, dragging                                |

The examples assume this alias:

```crystal
require "windowutil"

alias Window = WindowUtil::Window
```

`app` is a `Window::App` and `window` is a `Window`.

For the Wayland protocol itself, see the guides of the
[wayland](https://gitlab.com/shpeckman/wayland) shard.
