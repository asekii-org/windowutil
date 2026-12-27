require "c/sys/mman"

module WindowUtil
  class Window
    # :nodoc:
    #
    # libxkbcommon, loaded on first use. Without it keys carry only their code.
    class XkbLib
      Wayland::CLibrary.define "xkbcommon", "libxkbcommon.so.0", "xkb_", [
        context_new : Proc(Int32, Void*),
        context_unref : Proc(Void*, Nil),
        keymap_new_from_buffer : Proc(Void*, UInt8*, LibC::SizeT, Int32, Int32, Void*),
        keymap_unref : Proc(Void*, Nil),
        keymap_key_repeats : Proc(Void*, UInt32, Int32),
        state_new : Proc(Void*, Void*),
        state_unref : Proc(Void*, Nil),
        state_update_mask : Proc(Void*, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, Int32),
        state_key_get_one_sym : Proc(Void*, UInt32, UInt32),
        state_key_get_utf8 : Proc(Void*, UInt32, UInt8*, LibC::SizeT, Int32),
        state_key_get_layout : Proc(Void*, UInt32, UInt32),
        keymap_key_get_syms_by_level : Proc(Void*, UInt32, UInt32, UInt32, UInt32**, Int32),
        state_mod_name_is_active : Proc(Void*, UInt8*, Int32, Int32),
        compose_table_new_from_locale : Proc(Void*, UInt8*, Int32, Void*),
        compose_table_unref : Proc(Void*, Nil),
        compose_state_new : Proc(Void*, Int32, Void*),
        compose_state_unref : Proc(Void*, Nil),
        compose_state_feed : Proc(Void*, UInt32, Int32),
        compose_state_reset : Proc(Void*, Nil),
        compose_state_get_status : Proc(Void*, Int32),
        compose_state_get_utf8 : Proc(Void*, UInt8*, LibC::SizeT, Int32),
      ]
    end

    # :nodoc:
    #
    # Keymap, modifier state and compose state of one keyboard.
    class XkbKeyboard
      # Wayland sends evdev codes; XKB keycodes are 8 higher.
      CODE_OFFSET = 8_u32

      FORMAT_TEXT_V1 = 1
      MODS_EFFECTIVE = 8

      COMPOSING = 1
      COMPOSED  = 2
      CANCELLED = 3

      MODIFIER_NAMES = {
        {"Shift", Modifiers::Shift},
        {"Control", Modifiers::Ctrl},
        {"Mod1", Modifiers::Alt},
        {"Mod4", Modifiers::Super},
        {"Lock", Modifiers::CapsLock},
        {"Mod2", Modifiers::NumLock},
      }

      # Virtual modifiers that many keymaps map to Alt or Super, where they mean nothing more.
      VIRTUAL_NAMES = {
        {"Hyper", Modifiers::Hyper},
        {"Meta", Modifiers::Meta},
      }

      # The bits of Mod1 and Mod4.
      ALT_AND_SUPER = {8_u32, 64_u32}

      getter modifiers : Modifiers = Modifiers::None
      @virtual : Modifiers = Modifiers::None

      @keymap : Void* = Pointer(Void).null
      @state : Void* = Pointer(Void).null
      @compose_table : Void* = Pointer(Void).null
      @compose : Void* = Pointer(Void).null

      def self.create : XkbKeyboard?
        return unless xkb = XkbLib.get
        context = xkb.context_new.call(0)
        new(xkb, context) unless context.null?
      end

      def initialize(@xkb : XkbLib, @context : Void*)
        locale = {"LC_ALL", "LC_CTYPE", "LANG"}.each do |name|
          value = ENV[name]?
          break value if value && !value.empty?
        end
        @compose_table = @xkb.compose_table_new_from_locale.call(@context, (locale || "C").to_unsafe, 0)
        @compose = @xkb.compose_state_new.call(@compose_table, 0) unless @compose_table.null?
      end

      # Replaces the keymap with the one in the first *size* bytes of *fd*.
      def load(fd : Int32, size : UInt32) : Nil
        drop_keymap
        return if size == 0
        address = LibC.mmap(nil, size, LibC::PROT_READ, LibC::MAP_PRIVATE, fd, 0)
        return if address == LibC::MAP_FAILED
        text = address.as(UInt8*).to_slice(size)
        length = text.index(0_u8) || text.size
        @keymap = @xkb.keymap_new_from_buffer.call(@context, text.to_unsafe, LibC::SizeT.new(length), FORMAT_TEXT_V1, 0)
        LibC.munmap(address, size)
        return if @keymap.null?
        @state = @xkb.state_new.call(@keymap)
        @virtual = distinct_modifiers
      end

      def drop_keymap : Nil
        @xkb.state_unref.call(@state) unless @state.null?
        @xkb.keymap_unref.call(@keymap) unless @keymap.null?
        @state = @keymap = Pointer(Void).null
        @modifiers = Modifiers::None
        reset_compose
      end

      def update(depressed : UInt32, latched : UInt32, locked : UInt32, group : UInt32) : Nil
        return if @state.null?
        @xkb.state_update_mask.call(@state, depressed, latched, locked, 0_u32, 0_u32, group)
        @modifiers = active(MODIFIER_NAMES, @state) | (active(VIRTUAL_NAMES, @state) & @virtual)
      end

      private def active(names, state : Void*) : Modifiers
        names.reduce(Modifiers::None) do |active, (name, modifier)|
          @xkb.state_mod_name_is_active.call(state, name.to_unsafe, MODS_EFFECTIVE) > 0 ? active | modifier : active
        end
      end

      # The virtual modifiers that neither Alt nor Super sets.
      private def distinct_modifiers : Modifiers
        ALT_AND_SUPER.reduce(Modifiers::Hyper | Modifiers::Meta) do |distinct, bit|
          state = @xkb.state_new.call(@keymap)
          next distinct if state.null?
          @xkb.state_update_mask.call(state, bit, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32)
          aliased = active(VIRTUAL_NAMES, state)
          @xkb.state_unref.call(state)
          distinct & ~aliased
        end
      end

      def keysym(code : UInt32) : UInt32
        @state.null? ? 0_u32 : @xkb.state_key_get_one_sym.call(@state, code + CODE_OFFSET)
      end

      # Returns what the key gives in the current layout without modifiers.
      def base_keysym(code : UInt32) : UInt32
        return 0_u32 if @state.null?
        key = code + CODE_OFFSET
        layout = @xkb.state_key_get_layout.call(@state, key)
        syms = Pointer(UInt32).null
        count = @xkb.keymap_key_get_syms_by_level.call(@keymap, key, layout, 0_u32, pointerof(syms))
        count > 0 ? syms.value : 0_u32
      end

      def repeats?(code : UInt32) : Bool
        !@keymap.null? && @xkb.keymap_key_repeats.call(@keymap, code + CODE_OFFSET) != 0
      end

      # Feeds a pressed key to the compose state and returns its keysym and text.
      def press(code : UInt32) : {UInt32, String?}
        sym = keysym(code)
        return {sym, text(code)} if @compose.null? || sym == 0
        @xkb.compose_state_feed.call(@compose, sym)
        case @xkb.compose_state_get_status.call(@compose)
        when COMPOSING
          {sym, nil}
        when COMPOSED
          typed = read { |buffer, size| @xkb.compose_state_get_utf8.call(@compose, buffer, size) }
          reset_compose
          {sym, typed}
        when CANCELLED
          reset_compose
          {sym, nil}
        else
          {sym, text(code)}
        end
      end

      # Returns what the key types on its own, outside any compose sequence.
      def text(code : UInt32) : String?
        return if @state.null?
        read { |buffer, size| @xkb.state_key_get_utf8.call(@state, code + CODE_OFFSET, buffer, size) }
      end

      def reset_compose : Nil
        @xkb.compose_state_reset.call(@compose) unless @compose.null?
      end

      def destroy : Nil
        drop_keymap
        @xkb.compose_state_unref.call(@compose) unless @compose.null?
        @xkb.compose_table_unref.call(@compose_table) unless @compose_table.null?
        @compose = @compose_table = Pointer(Void).null
        @xkb.context_unref.call(@context) unless @context.null?
        @context = Pointer(Void).null
      end

      private def read(& : UInt8*, LibC::SizeT -> Int32) : String?
        buffer = uninitialized UInt8[64]
        size = yield buffer.to_unsafe, LibC::SizeT.new(buffer.size)
        return if size <= 0
        typed = String.new(buffer.to_slice[0, Math.min(size, buffer.size - 1)])
        typed unless typed.each_char.all?(&.control?)
      end
    end
  end
end
