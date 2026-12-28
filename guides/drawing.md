---
title: Drawing
description: Style a window, draw into its canvas, redraw parts of it, and handle scale.
tags: [drawing, style, canvas, scale, egl, vulkan]
---

# Drawing

## Style

```crystal
window.style = Window::Style.new(
  background: 0x1e1e2eb0,
  radius: 12,
  shadow: Window::Shadow.new(size: 32, color: 0x00000080, offset: {0, 8}),
  blur: true
)
```

- Colors are `0xRRGGBBAA`. The last two digits are opacity: `ff` is solid, `00` invisible.
- `blur` blurs what is behind the window, so it shows only through a translucent background.
- The shadow lies outside the window. It takes no input and does not count towards the size.
- Maximized and fullscreen windows have no shadow and square corners. Tiled edges lose both as well.

Blur needs `ext_background_effect_manager_v1` or KDE's older `org_kde_kwin_blur_manager`; without it the window is plain translucent. The shadow needs `wl_subcompositor` and `wp_viewporter`.

## Canvas

`on_draw` draws with the CPU. The background is already painted, and rounded corners are cut afterwards.

```crystal
window.on_draw do |canvas|
  canvas.fill_rect(0, 0, canvas.width, 32, Window::Color.new(255, 255, 255, 24))
end
```

The canvas has `clear` and `fill_rect` only. For text, images and curves, write to `pixels` yourself or through a drawing library:

```crystal
window.on_draw do |canvas|
  pixels = canvas.pixels
  canvas.pixel_height.times do |y|
    canvas.pixel_width.times do |x|
      pixels[y * canvas.pixel_width + x] = 0xff000000_u32 | (x & 0xff).to_u32
    end
  end
end
```

Pixels are `0xAARRGGBB` with *premultiplied* alpha: multiply red, green and blue by the opacity. Half-transparent white is `0x80808080`, not `0x80ffffff`. Cairo calls this format `ARGB32`.

The canvas is valid only inside the block.

## Partial redraws

`redraw` repaints the whole window. When little has changed, pass the changed area in logical units:

```crystal
window.redraw(20, 40, 2, 18)   # text cursor
window.redraw(700, 10, 80, 20) # clock
```

The draw block runs once per frame and may draw everything as usual: `clear` and `fill_rect` only touch the damaged areas, and the rest keeps the previous frame. Areas requested between two frames are collected. The first frame and every change of size, scale, style or window state repaint everything.

Code that writes to `pixels` must stay inside `canvas.damage`, a list of rectangles in real pixels that never overlap:

```crystal
window.on_draw do |canvas|
  canvas.damage.each do |rect|
    (rect.y...rect.bottom).each do |y|
      canvas.pixels[y * canvas.pixel_width + rect.x, rect.width].fill(0xff202020_u32)
    end
  end
end
```

This pays off in large windows. A small window repaints so fast that `redraw` is fine.

## Scale

Positions and sizes are logical units, the same on every screen. `Window#scale` says how many pixels one unit covers and can be fractional, such as 1.25. `fill_rect` converts for you; `pixels`, `pixel_width` and `pixel_height` are real pixels.

## EGL and Vulkan

Use `on_render` instead of `on_draw`:

```crystal
window.on_render do |frame|
  # 1. Resize the swapchain or wl_egl_window to the frame's pixel size.
  size = {frame.pixel_width, frame.pixel_height}
  # 2. Render, then present before the block returns.
end
```

Create the GPU surface from `App#display_ptr` (`wl_display*`) and `Window#surface_ptr` (`wl_surface*`).

- **Present inside the block.** The present is what shows the frame.
- **Do not wait for vsync.** Use swap interval 0 in EGL or mailbox mode in Vulkan. The app already paces frames, and a waiting swap blocks every window.
- **Paint the background yourself**, with premultiplied alpha. Round the corners by `frame.corners`, which are logical units: multiply by `frame.scale`.
- **Partial redraws are optional.** `frame.damage` lists what changed since the previous frame, in pixels from the top left. Your swapchain buffer may be older than that, so check its age before you repaint only the damage, as [shown below](#partial-redraws). Pass the list to `eglSwapBuffersWithDamage`, which counts from the bottom left, or to `VK_KHR_incremental_present`.
- **Release GPU objects before `Window#close`.**

Shadow and blur keep working. EGL and Vulkan have been tested on KWin, with AMD and NVIDIA drivers.

### Drawing at your own time

`on_render` draws when the window asks. A program with its own render loop uses `on_redraw` to learn that a frame is needed, and `present` to draw it later:

```crystal
needed = false
window.on_redraw { needed = true }

while app.step(16.milliseconds)
  next unless needed
  needed = false
  window.present do |frame|
    # Draw frame.pixel_width by frame.pixel_height pixels, then swap buffers.
  end
end
```

`present` returns false when there is nothing to draw on: the window is closed, hidden or not configured yet. `Event::FrameShown` reports when a frame reached the screen.

`present` also takes a `wl_buffer` you made yourself, for example from a dma-buf:
`window.present(buffer)`. Don't write to its memory again until the compositor
sends the release event of the buffer.

### Partial redraws

A swapchain hands out its buffers in turn, so the one you get misses the changes of the frames drawn since it was last shown. Remember the damage of the last few frames and repaint what the buffer missed:

```crystal
require "windowutil"

class DamageHistory
  LIMIT = 4

  @frames = [] of Array(WindowUtil::Window::Rect)
  @size = {0, 0}

  # Returns the areas to repaint in a buffer last shown *age* frames ago.
  # An *age* of 0 means its content is unknown.
  def areas(frame : WindowUtil::Window::RenderFrame, age : Int32) : Array(WindowUtil::Window::Rect)
    size = {frame.pixel_width, frame.pixel_height}
    @frames.clear if size != @size
    @size = size
    @frames.unshift(frame.damage.to_a)
    @frames.pop if @frames.size > LIMIT
    return @frames.first(age).flatten if 0 < age <= @frames.size
    [WindowUtil::Window::Rect.new(0, 0, frame.pixel_width, frame.pixel_height)]
  end
end
```

Call `areas` once in every frame, and draw each area with the scissor set to it. Clear the area first when you draw with blending, because areas of different frames can overlap.

|         | EGL                                                                       | Vulkan                                                                  |
|---------|---------------------------------------------------------------------------|-------------------------------------------------------------------------|
| Age     | `eglQuerySurface` with `EGL_BUFFER_AGE_EXT`, after `eglMakeCurrent`       | Frames since you last presented this swapchain image, 0 for a new image |
| Scissor | From the bottom left: `y = frame.pixel_height - area.y - area.height`     | From the top left, as given                                             |
| Present | `eglSwapBuffersWithDamage` with `frame.damage`, also from the bottom left | `VkPresentRegionsKHR` with `frame.damage`, as given                     |

Present only `frame.damage`, not the repainted areas: the compositor already has the older changes.
