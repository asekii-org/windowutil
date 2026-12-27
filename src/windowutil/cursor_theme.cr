module WindowUtil
  class Window
    # :nodoc:
    #
    # libwayland-cursor, loaded on first use. Without it, and without the cursor
    # shape protocol, every cursor shape is a plain arrow.
    class CursorLib
      # `struct wl_cursor_image`
      @[Extern]
      struct Image
        getter width : UInt32 = 0
        getter height : UInt32 = 0
        getter hotspot_x : UInt32 = 0
        getter hotspot_y : UInt32 = 0
        getter delay : UInt32 = 0
      end

      # `struct wl_cursor`
      @[Extern]
      struct Entry
        getter image_count : UInt32 = 0
        getter images : Pointer(Pointer(Image)) = Pointer(Pointer(Image)).null
        getter name : Pointer(UInt8) = Pointer(UInt8).null
      end

      Wayland::CLibrary.define "wayland-cursor", "libwayland-cursor.so.0", "wl_cursor_", [
        theme_load : Proc(UInt8*, Int32, Void*, Void*),
        theme_destroy : Proc(Void*, Nil),
        theme_get_cursor : Proc(Void*, UInt8*, Entry*),
        image_get_buffer : Proc(Image*, Void*),
      ]
    end

    # :nodoc:
    # One frame of a cursor of the theme. The theme owns the buffer: never destroy it.
    record ThemedCursor,
      buffer : Wayland::Protocol::WlBuffer,
      width : Int32,
      height : Int32,
      hotspot_x : Int32,
      hotspot_y : Int32,
      scale : Int32,
      delay : Time::Span

    # :nodoc:
    # The user's cursor theme, loaded once for each scale it is shown at.
    class CursorThemes
      DEFAULT_SIZE = 24
      # Tried in order when the theme lacks a shape.
      FALLBACKS = {"default", "left_ptr"}

      @themes = {} of Int32 => Void*

      def initialize(@app : App)
      end

      # Returns the frames of *shape*, none if there is no theme.
      def find(shape : Cursor, scale : Float64) : Array(ThemedCursor)
        none = [] of ThemedCursor
        return none unless lib_cursor = CursorLib.get
        scale = Math.max(1, scale.ceil.to_i)
        theme = @themes[scale] ||= load(lib_cursor, scale)
        return none if theme.null?
        entry = lib_cursor.theme_get_cursor.call(theme, shape.to_s.underscore.tr("_", "-").to_unsafe)
        FALLBACKS.each do |name|
          break unless entry.null?
          entry = lib_cursor.theme_get_cursor.call(theme, name.to_unsafe)
        end
        return none if entry.null?
        Array.new(entry.value.image_count.to_i) { |index| wrap(lib_cursor, entry.value.images[index], scale) }.compact
      end

      # Cursor surfaces must be gone by now.
      def destroy : Nil
        if lib_cursor = CursorLib.get
          @themes.each_value { |theme| lib_cursor.theme_destroy.call(theme) unless theme.null? }
        end
        @themes.clear
      end

      private def load(lib_cursor : CursorLib, scale : Int32) : Void*
        size = ENV["XCURSOR_SIZE"]?.try(&.to_i?) || DEFAULT_SIZE
        size = DEFAULT_SIZE unless 0 < size <= 1024
        name = ENV["XCURSOR_THEME"]?.presence
        lib_cursor.theme_load.call(name ? name.to_unsafe : Pointer(UInt8).null, size * scale, @app.shm.id.as_ptr.as(Void*))
      end

      private def wrap(lib_cursor : CursorLib, image : CursorLib::Image*, scale : Int32) : ThemedCursor?
        raw = lib_cursor.image_get_buffer.call(image)
        return if raw.null?
        id = Wayland::ObjectId.from_ptr(Wayland::Protocol::WlBuffer.interface, raw.as(Wayland::LibWayland::WlProxy*))
        width, height = image.value.width.to_i, image.value.height.to_i
        # A theme may lack the size asked for, and a buffer whose size is no
        # multiple of its scale is a protocol error.
        until width.divisible_by?(scale) && height.divisible_by?(scale)
          scale -= 1
        end
        ThemedCursor.new(Wayland::Protocol::WlBuffer.from_id(@app.connection, id), width, height,
          image.value.hotspot_x.to_i // scale, image.value.hotspot_y.to_i // scale, scale,
          image.value.delay.milliseconds)
      end
    end
  end
end
