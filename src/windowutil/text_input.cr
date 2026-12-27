module WindowUtil
  class Window
    # What a text field is for, so an input method can adapt to it.
    enum TextPurpose : UInt32
      Normal
      Alpha
      Digits
      Number
      Phone
      Url
      Email
      Name
      Password
      Pin
      Date
      Time
      Datetime
      Terminal
    end

    # Behaviour a text field asks of the input method.
    @[Flags]
    enum TextHints : UInt32
      Completion
      Spellcheck
      AutoCapitalization
      Lowercase
      Uppercase
      Titlecase
      HiddenText
      SensitiveData
      Latin
      Multiline
    end

    # Describes the text field that has the focus inside a window.
    #
    # ```
    # window.text_input = WindowUtil::Window::TextInput.new(20, 40, 1, 18, text: "héllo", cursor: 6)
    # ```
    struct TextInput
      # Longest text the protocol carries, in bytes.
      private LIMIT = 4000

      # Left edge of the text cursor in the window.
      getter x : Int32

      # Top edge of the text cursor in the window.
      getter y : Int32

      # Width of the text cursor.
      getter width : Int32

      # Height of the text cursor.
      getter height : Int32

      # What the field is for.
      getter purpose : TextPurpose

      # Behaviour asked of the input method.
      getter hints : TextHints

      # Text around the cursor without the preedit, or nil when not shared.
      getter text : String?

      # Byte offset of the cursor in `#text`.
      getter cursor : Int32

      # Byte offset of the other end of the selection in `#text`.
      getter anchor : Int32

      # Creates a description from the text cursor's rectangle in the window.
      #
      # *cursor* and *anchor* are byte offsets into *text*; without *anchor*
      # nothing is selected. Raises `ArgumentError` if either is outside *text*
      # or inside a character, or if *text* contains a null character.
      def initialize(@x, @y, @width, @height, *, @purpose = TextPurpose::Normal, @hints = TextHints::None,
                     @text = nil, @cursor = 0, anchor : Int32? = nil)
        @anchor = anchor || @cursor
        content = @text || ""
        raise ArgumentError.new("text contains a null character") if content.includes?('\0')
        {@cursor, @anchor}.each do |offset|
          unless TextInput.boundary?(content, offset)
            raise ArgumentError.new("offset #{offset} is not a character boundary of the text")
          end
        end
      end

      # :nodoc:
      def self.boundary?(text : String, offset : Int32) : Bool
        return false unless 0 <= offset <= text.bytesize
        offset == text.bytesize || (text.to_unsafe[offset] & 0xc0) != 0x80
      end

      # Returns whether *other* is the same kind of field, which the protocol
      # fixes when a field is enabled.
      #
      # :nodoc:
      def same_field?(other : TextInput) : Bool
        purpose == other.purpose && hints == other.hints && text.nil? == other.text.nil?
      end

      # :nodoc:
      def same_text?(other : TextInput) : Bool
        text == other.text && cursor == other.cursor && anchor == other.anchor
      end

      # Returns the part of the text that fits the protocol, with its offsets.
      #
      # :nodoc:
      def surrounding : {String, Int32, Int32}?
        return unless text = @text
        size = text.bytesize
        return {text, @cursor, @anchor} if size <= LIMIT

        # Centre on the selection, or on the cursor when that is too long.
        low, high = {@cursor, @anchor}.minmax
        low = high = @cursor if high - low > LIMIT
        first = (low - (LIMIT - (high - low)) // 2).clamp(0, size - LIMIT)
        first, last = shrink(text, first, first + LIMIT)
        {text.byte_slice(first, last - first), @cursor - first, @anchor.clamp(first, last) - first}
      end

      # Limits a deletion around the cursor to whole characters of the text.
      #
      # :nodoc:
      def deletable(before : UInt32, after : UInt32) : {Int32, Int32}
        before = before.clamp(0_u32, Int32::MAX.to_u32).to_i
        after = after.clamp(0_u32, Int32::MAX.to_u32).to_i
        return {before, after} unless text = @text
        first = @cursor - Math.min(before, @cursor)
        last = @cursor + Math.min(after, text.bytesize - @cursor)
        first, last = shrink(text, first, last)
        {@cursor - first, last - @cursor}
      end

      # Moves both ends inwards to the nearest character boundaries.
      private def shrink(text : String, first : Int32, last : Int32) : {Int32, Int32}
        while !TextInput.boundary?(text, first)
          first += 1
        end
        while !TextInput.boundary?(text, last)
          last -= 1
        end
        {first, last}
      end
    end

    # The input method of one seat, such as an IME or an on-screen keyboard.
    #
    # :nodoc:
    class InputMethod
      @proxy : Wayland::Protocol::ZwpTextInputV3? = nil
      @window : Window? = nil

      # Description the compositor has, nil while the field is disabled.
      @sent : TextInput? = nil

      # Commits so far, which `done` events refer to.
      @commits = 0_u32

      # Whether the last `done` answered an older state than the one sent.
      @held = false
      @applying = false
      @shown = false

      # Collected until `done`.
      @preedit = ""
      @selection : Range(Int32, Int32)? = nil
      @text : String? = nil
      @delete = {0_u32, 0_u32}

      def initialize(@seat : Seat)
      end

      def attach(manager : Wayland::Protocol::ZwpTextInputManagerV3, seat : Wayland::Protocol::WlSeat, handle : Wayland::QueueHandle(App)) : Nil
        input = self
        @proxy = manager.get_text_input(seat, handle) { |_, _, event, _, _, _| input.handle(event) }
      end

      def handle(event) : Nil
        case event
        when Wayland::Protocol::ZwpTextInputV3::Event::Enter
          leave
          if window = @window = @seat.app.window_for(event.surface)
            update(window)
          end
        when Wayland::Protocol::ZwpTextInputV3::Event::Leave
          leave
        when Wayland::Protocol::ZwpTextInputV3::Event::PreeditString
          @preedit = event.text || ""
          @selection = selection(@preedit, event.cursor_begin, event.cursor_end)
        when Wayland::Protocol::ZwpTextInputV3::Event::CommitString
          @text = event.text
        when Wayland::Protocol::ZwpTextInputV3::Event::DeleteSurroundingText
          @delete = {event.before_length, event.after_length}
        when Wayland::Protocol::ZwpTextInputV3::Event::Done
          done(event.serial)
        end
      end

      # Brings the compositor up to date with the window's text field.
      def update(window : Window) : Nil
        return unless @window.same?(window)
        wanted = window.text_input unless window.closed?
        sent = @sent
        return if wanted == sent

        if wanted.nil?
          disable
        elsif sent.nil? || !sent.same_field?(wanted)
          enable(wanted)
        elsif !@held && !@applying
          # Otherwise the next matching `done` sends it.
          send(wanted, sent, Wayland::Protocol::ZwpTextInputV3::ChangeCause::Other)
        end
      end

      def forget(window : Window) : Nil
        leave if @window.same?(window)
      end

      def destroy : Nil
        leave
        @proxy.try(&.destroy)
        @proxy = nil
      end

      private def leave : Nil
        disable
        @window = nil
      end

      private def enable(input : TextInput) : Nil
        return unless proxy = @proxy
        proxy.enable
        proxy.set_content_type(
          Wayland::Protocol::ZwpTextInputV3::ContentHint.new(input.hints.value),
          Wayland::Protocol::ZwpTextInputV3::ContentPurpose.new(input.purpose.value))
        stage(proxy, input)
        @sent = input
        @held = false
        commit(proxy)
        clear_preedit
      end

      private def disable : Nil
        reset_pending
        @held = false
        return unless @sent && (proxy = @proxy)
        @sent = nil
        proxy.disable
        commit(proxy)
        clear_preedit
      end

      private def send(input : TextInput, previous : TextInput, cause : Wayland::Protocol::ZwpTextInputV3::ChangeCause) : Nil
        return unless proxy = @proxy
        proxy.set_text_change_cause(cause) unless input.same_text?(previous)
        stage(proxy, input)
        @sent = input
        commit(proxy)
      end

      private def stage(proxy : Wayland::Protocol::ZwpTextInputV3, input : TextInput) : Nil
        if surrounding = input.surrounding
          proxy.set_surrounding_text(*surrounding)
        end
        proxy.set_cursor_rectangle(input.x, input.y, input.width, input.height)
      end

      private def commit(proxy : Wayland::Protocol::ZwpTextInputV3) : Nil
        proxy.commit
        @commits &+= 1
      end

      private def done(serial : UInt32) : Nil
        preedit, selection, text, delete = @preedit, @selection, @text, @delete
        reset_pending
        return unless (window = @window) && (sent = @sent)

        @held = serial != @commits
        @applying = true
        begin
          before, after = sent.deletable(*delete)
          deleting = before > 0 || after > 0
          text = nil if text.try(&.empty?)
          clear_preedit if deleting || text
          emit(window, Event::TextDeleted.new(@seat, before, after)) if deleting
          emit(window, Event::TextCommitted.new(@seat, text)) if text
          if preedit.empty?
            clear_preedit
          elsif @sent
            @seat.stop_repeat
            @shown = true
            emit(window, Event::PreeditChanged.new(@seat, preedit, selection))
          end
        ensure
          @applying = false
        end
        answer(window)
      end

      # Sends what handlers changed in response to the input method.
      private def answer(window : Window) : Nil
        return if @held || window.closed? || !@window.same?(window)
        wanted = window.text_input
        sent = @sent
        return if wanted.nil? || sent.nil? || wanted == sent
        send(wanted, sent, Wayland::Protocol::ZwpTextInputV3::ChangeCause::InputMethod)
      end

      private def clear_preedit : Nil
        return unless @shown
        @shown = false
        if window = @window
          window.deliver(Event::PreeditChanged.new(@seat, "", nil)) unless window.closed?
        end
      end

      # A handler of an earlier event may have closed or left the field.
      private def emit(window : Window, event) : Nil
        window.deliver(event) if @sent && @window.same?(window) && !window.closed?
      end

      private def reset_pending : Nil
        @preedit = ""
        @selection = nil
        @text = nil
        @delete = {0_u32, 0_u32}
      end

      # Returns nil for a hidden cursor and for offsets that split a character.
      private def selection(text : String, first : Int32, last : Int32) : Range(Int32, Int32)?
        return unless TextInput.boundary?(text, first) && TextInput.boundary?(text, last)
        first, last = {first, last}.minmax
        first...last
      end
    end
  end
end
