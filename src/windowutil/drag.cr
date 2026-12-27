module WindowUtil
  class Window
    # What may happen to dragged content when it is dropped.
    @[Flags]
    enum DragActions
      # The target gets a copy, the origin keeps its content.
      Copy = 1
      # The target takes the content over, the origin deletes it.
      Move = 2
    end

    # Content being dragged over a window, and then maybe dropped on it.
    #
    # A drag is refused until `#accept` is called, usually on
    # `Event::DragEntered`. The content is read on `Event::Dropped`:
    #
    # ```
    # case event
    # when WindowUtil::Window::Event::DragEntered
    #   event.drag.accept("text/uri-list")
    # when WindowUtil::Window::Event::Dropped
    #   event.drag.read("text/uri-list") { |bytes| open(bytes) if bytes }
    # end
    # ```
    #
    # The origin is told that the drop worked once every read started by the
    # `Event::Dropped` handler, or by the blocks of those reads, has succeeded.
    # Without any read, or when one fails, it is told that the drop failed, so
    # that moved content is never lost.
    class DragOffer
      # Returns the seat whose pointer or finger drags.
      getter seat : Seat

      # Returns the accepted type, or nil while the drag is refused.
      getter accepted : String? = nil

      # :nodoc:
      getter offer : DataOffer

      @dropped = false
      @handled = false
      @received = false
      @failed = false
      @held = false
      @finishing = false
      @reading = 0

      # :nodoc:
      def initialize(@seat : Seat, @clipboard : DataClipboard, @offer : DataOffer, @serial : UInt32)
      end

      # Returns the offered types in the order the origin prefers them.
      def mime_types : Array(String)
        @offer.mime_types
      end

      # Returns whether `#read_text` can work.
      def text? : Bool
        @offer.text?
      end

      # Returns the actions the origin allows.
      def actions : DragActions
        @offer.source_actions
      end

      # Returns the action a drop would have now, none while there is no agreement.
      #
      # The user may change it during the drag, usually with a modifier key.
      def action : DragActions
        @accepted ? @offer.action : DragActions::None
      end

      # Tells the origin that a drop here takes *mime_type*, with one of *actions*.
      #
      # Prefers *preferred*, or copying when both actions are given. Returns false when
      # the type is not offered or the drag is already over.
      def accept(mime_type : String, actions : DragActions = DragActions::Copy, preferred : DragActions? = nil) : Bool
        return false if @dropped || actions.none? || !mime_types.includes?(mime_type)
        @accepted = mime_type
        @offer.accept(@serial, mime_type, actions, preferred)
        @seat.app.wake
        true
      end

      # Accepts the drag as text, in the best type offered; see `#accept`.
      def accept_text(actions : DragActions = DragActions::Copy) : Bool
        type = @offer.text_type
        type ? accept(type, actions) : false
      end

      # Refuses the drag again, for example over a part that takes no drops.
      def refuse : Nil
        return release if @dropped
        return if @accepted.nil?
        @accepted = nil
        @offer.accept(@serial, nil, DragActions::None)
        @seat.app.wake
      end

      # Asks for the content as *mime_type*; see `Offer#read`.
      def read(mime_type : String, &done : Bytes? ->) : Bool
        dropped = @dropped
        track(@offer.read(mime_type) do |bytes|
          done.call(bytes)
          complete(!bytes.nil?, dropped)
        end)
      end

      # Asks for the content as text; see `Offer#read_text`.
      def read_text(&done : String? ->) : Bool
        dropped = @dropped
        track(@offer.read_text do |text|
          done.call(text)
          complete(!text.nil?, dropped)
        end)
      end

      # :nodoc:
      # Runs the drop handler, then ends the offer as soon as its reads are done.
      def drop(& : ->) : Nil
        @dropped = true
        yield
        @handled = true
        settle
      end

      private def track(started : Bool) : Bool
        @reading += 1 if started
        started
      end

      # A failed preview during the drag says nothing about the drop.
      private def complete(success : Bool, dropped : Bool) : Nil
        @reading -= 1
        if success
          @received = true
        elsif dropped
          @failed = true
        end
        settle
      end

      # Keeps the offer after the `Event::Dropped` handler returns, until `#finish` or `#refuse`.
      #
      # Called before the drop, it also delivers a drop of which no type was accepted.
      def hold : Nil
        @held = true unless @handled
      end

      # Returns whether the offer waits for `#finish` or `#refuse`.
      def held? : Bool
        @held
      end

      # Tells the source that a held drop was taken, once running reads end.
      #
      # Returns false unless the drop is held.
      def finish : Bool
        return false unless @held && @dropped
        @held = false
        @finishing = true
        settle
        true
      end

      private def release : Nil
        return unless @held
        @held = false
        @failed = true
        settle
      end

      private def settle : Nil
        return if @held || !@handled || @reading > 0
        @offer.finish if (@finishing || @received && !@failed) && @accepted && !action.none?
        @clipboard.discard(@offer)
        @seat.app.wake
      end
    end

    # :nodoc:
    # A drag this program started, kept until the target is done with it.
    class DragSource
      getter window : Window
      getter payload : Payload
      getter proxy : Wayland::Protocol::WlDataSource
      property action = DragActions::None
      @icon : Picture?

      def initialize(@window : Window, @payload : Payload, @proxy : Wayland::Protocol::WlDataSource, @icon : Picture?)
      end

      def hide_icon : Nil
        icon = @icon
        @icon = nil
        icon.try(&.destroy)
      end

      def destroy : Nil
        @proxy.destroy
        hide_icon
      end
    end

    # :nodoc:
    # Both directions of drag-and-drop on one seat.
    #
    # Sources belong to the seat, not to the window they came from: content
    # may be asked for after that window has closed.
    class DragAndDrop
      @hover : DragOffer? = nil
      @window : Window? = nil
      @x = 0.0
      @y = 0.0

      def initialize(@seat : Seat, @clipboard : DataClipboard)
        @sources = [] of DragSource
      end

      def enter(offer : DataOffer?, window : Window?, serial : UInt32, x : Float64, y : Float64) : Nil
        leave
        return unless offer
        drag = DragOffer.new(@seat, @clipboard, offer, serial)
        @hover = drag
        @window = window
        @x = x
        @y = y
        window.try(&.deliver(Event::DragEntered.new(@seat, drag, x, y)))
      end

      def motion(time : UInt32, x : Float64, y : Float64) : Nil
        return unless drag = @hover
        @x = x
        @y = y
        @window.try(&.deliver(Event::DragMoved.new(@seat, drag, time, x, y)))
      end

      def leave : Nil
        return unless drag = @hover
        window = @window
        @hover = nil
        @window = nil
        window.try(&.deliver(Event::DragLeft.new(@seat, drag)))
        @clipboard.discard(drag.offer)
      end

      def drop : Nil
        return unless drag = @hover
        window = @window
        return leave unless window && (drag.accepted || drag.held?)
        # A leave may follow; it must not end the offer while it is being read.
        @hover = nil
        @window = nil
        drag.drop { window.deliver(Event::Dropped.new(@seat, drag, @x, @y)) }
      end

      def start(device : Wayland::Protocol::WlDataDevice, manager : Wayland::Protocol::WlDataDeviceManager, window : Window,
                payload : Payload, actions : DragActions, serial : UInt32, icon : Picture?) : Nil
        # Before version 3 nothing tells when a target is done.
        release_all if manager.version < 3

        drags = self
        proxy = manager.create_data_source(@seat.app.handle) do |_, source, event, _, _, _|
          drags.provide(source, event)
        end
        payload.mime_types.each { |type| proxy.offer(type) }
        proxy.set_actions(DataOffer.wire(actions)) if manager.version >= 3
        source = DragSource.new(window, payload, proxy, icon)
        source.action = DragActions::Copy if manager.version < 3
        @sources << source
        device.start_drag(proxy, window.surface, icon.try(&.surface), serial)
        icon.try(&.show)
      end

      def provide(proxy : Wayland::Protocol::WlDataSource, event) : Nil
        return unless source = @sources.find(&.proxy.==(proxy))
        case event
        when Wayland::Protocol::WlDataSource::Event::Send
          @seat.app.transfers.write(event.fd, source.payload, event.mime_type)
        when Wayland::Protocol::WlDataSource::Event::Target
          source.window.deliver(Event::DragTargetChanged.new(@seat, event.mime_type))
        when Wayland::Protocol::WlDataSource::Event::Action
          source.action = DataOffer.actions(event.dnd_action.raw)
          source.window.deliver(Event::DragActionChanged.new(@seat, source.action))
        when Wayland::Protocol::WlDataSource::Event::DndDropPerformed
          source.hide_icon
          source.window.deliver(Event::DragReleased.new(@seat))
        when Wayland::Protocol::WlDataSource::Event::DndFinished
          finish(source, source.action)
        when Wayland::Protocol::WlDataSource::Event::Cancelled
          finish(source, DragActions::None)
        end
      end

      # The offer stays until the compositor sends the leave: destroying it
      # earlier would cancel the drag for every other window too.
      def forget(window : Window) : Nil
        @window = nil if window.same?(@window)
      end

      def destroy : Nil
        @hover = nil
        @window = nil
        release_all
      end

      private def finish(source : DragSource, action : DragActions) : Nil
        @sources.reject!(&.same?(source))
        source.destroy
        source.window.deliver(Event::DragFinished.new(@seat, action))
      end

      private def release_all : Nil
        @sources.each(&.destroy)
        @sources.clear
      end
    end
  end
end
