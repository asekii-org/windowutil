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

The Wayland protocol itself is under `WindowUtil::Wayland`, a copy of the
[wayland](https://gitlab.com/shpeckman/wayland) shard; its guides apply to the
copy too.
