module WindowUtil
  class Window
    # What the user copied last, shared by all programs on a seat.
    #
    # `Seat#clipboard` is filled by an explicit copy, `Seat#primary_selection`
    # by selecting text and read by a middle click. The compositor only shows
    # the content to the program with keyboard focus, so look at it when the
    # user pastes or on `Event::FocusGained`, not before.
    #
    # ```
    # seat.clipboard.copy("hello")
    # seat.clipboard.read_text { |text| insert(text) if text }
    # ```
    #
    # Copied content lives in this program: unless a clipboard manager keeps
    # it, it is gone once the `App` closes.
    abstract class Clipboard
      @offer : Offer? = nil
      @pending : Offer? = nil

      # Returns what this program copied last, or nil once it was cleared or
      # another program replaced it.
      #
      # It answers a paste of your own content without a transfer.
      getter copied : Payload? = nil

      # :nodoc:
      def initialize(@seat : Seat)
        @offers = {} of Wayland::ObjectId => Offer
      end

      # Returns whether the compositor has this clipboard.
      abstract def supported? : Bool

      # Returns the types of the current content, empty when there is none.
      def mime_types : Array(String)
        @offer.try(&.mime_types) || [] of String
      end

      # Returns whether `#read_text` can work.
      def text? : Bool
        @offer.try(&.text?) || false
      end

      # Asks for the content as *mime_type*; see `Offer#read`.
      def read(mime_type : String, &done : Bytes? ->) : Bool
        @offer.try(&.read(mime_type, &done)) || false
      end

      # Asks for the content as text; see `Offer#read_text`.
      def read_text(&done : String? ->) : Bool
        @offer.try(&.read_text(&done)) || false
      end

      # Replaces the content with *text* and returns whether the request was made.
      #
      # Compositors only accept this as the answer to a key, button, touch or
      # pen press, so it returns false before the first one.
      def copy(text : String) : Bool
        copy(Payload.text(text))
      end

      # Replaces the content with *payload*; see the overload for text.
      def copy(payload : Payload) : Bool
        payload.empty? ? false : replace(payload)
      end

      # Empties the clipboard and returns whether the request was made.
      def clear : Bool
        replace(nil)
      end

      # :nodoc:
      def destroy : Nil
        @offer = nil
        @pending = nil
        @copied = nil
        @offers.each_value(&.destroy)
        @offers.clear
      end

      private abstract def publish(payload : Payload?, serial : UInt32) : Bool

      private def replace(payload : Payload?) : Bool
        return false unless serial = @seat.selection_serial
        return false unless publish(payload, serial)
        @copied = payload
        @seat.app.wake
        true
      end

      # Keeps a new offer until an event tells what it is for.
      private def arrive(offer : Offer) : Nil
        @pending.try { |unclaimed| discard(unclaimed) }
        @pending = offer
        @offers[offer.id] = offer
      end

      private def claim(id : Wayland::ObjectId) : Offer?
        offer = @offers[id]?
        @pending = nil if offer && offer.same?(@pending)
        offer
      end

      private def select_offer(offer : Offer?) : Nil
        previous = @offer
        @offer = offer
        discard(previous) if previous && !previous.same?(offer)
      end

      # :nodoc:
      def discard(offer : Offer) : Nil
        @pending = nil if offer.same?(@pending)
        # Ids are reused, so a destroyed offer must not be found any more.
        @offers.delete(offer.id)
        offer.destroy
      end
    end

    # :nodoc:
    class DataOffer < Offer
      @proxy : Wayland::Protocol::WlDataOffer?

      # What a drag allows, and what was agreed on.
      getter source_actions : DragActions
      getter action : DragActions

      # Leaves out "ask" and whatever later versions add.
      def self.actions(raw : UInt32) : DragActions
        DragActions.new((raw & DragActions::All.value).to_i32)
      end

      def self.wire(actions : DragActions) : Wayland::Protocol::WlDataDeviceManager::DndAction
        Wayland::Protocol::WlDataDeviceManager::DndAction.from_value(actions.value)
      end

      def initialize(app : App, proxy : Wayland::Protocol::WlDataOffer)
        super(app, proxy.id)
        @proxy = proxy
        # Before version 3 there are no actions; every drop is a copy.
        @source_actions = @action = proxy.version < 3 ? DragActions::Copy : DragActions::None
      end

      def accept(serial : UInt32, mime_type : String?, actions : DragActions, preferred : DragActions? = nil) : Nil
        return unless proxy = @proxy
        proxy.accept(serial, mime_type)
        if proxy.version >= 3
          preferred ||= actions.copy? ? DragActions::Copy : actions
          proxy.set_actions(DataOffer.wire(actions), DataOffer.wire(preferred))
        end
        @app.wake
      end

      def finish : Nil
        return unless proxy = @proxy
        proxy.finish if proxy.version >= 3
      end

      def handle(event) : Nil
        case event
        when Wayland::Protocol::WlDataOffer::Event::Offer
          @mime_types << event.mime_type
        when Wayland::Protocol::WlDataOffer::Event::SourceActions
          @source_actions = DataOffer.actions(event.source_actions.raw)
        when Wayland::Protocol::WlDataOffer::Event::Action
          @action = DataOffer.actions(event.dnd_action.raw)
        end
      end

      def destroy : Nil
        proxy = @proxy
        @proxy = nil
        proxy.try(&.destroy)
      end

      private def live? : Bool
        !@proxy.nil?
      end

      private def receive(mime_type : String, pipe : ::IO::FileDescriptor) : Nil
        @proxy.try(&.receive(mime_type, pipe))
      end
    end

    # :nodoc:
    class PrimaryOffer < Offer
      @proxy : Wayland::Protocol::ZwpPrimarySelectionOfferV1?

      def initialize(app : App, proxy : Wayland::Protocol::ZwpPrimarySelectionOfferV1)
        super(app, proxy.id)
        @proxy = proxy
      end

      def handle(event) : Nil
        case event
        when Wayland::Protocol::ZwpPrimarySelectionOfferV1::Event::Offer
          @mime_types << event.mime_type
        end
      end

      def destroy : Nil
        proxy = @proxy
        @proxy = nil
        proxy.try(&.destroy)
      end

      private def live? : Bool
        !@proxy.nil?
      end

      private def receive(mime_type : String, pipe : ::IO::FileDescriptor) : Nil
        @proxy.try(&.receive(mime_type, pipe))
      end
    end

    # :nodoc:
    class DataClipboard < Clipboard
      @device : Wayland::Protocol::WlDataDevice? = nil
      @drags : DragAndDrop? = nil

      def initialize(seat : Seat)
        super(seat)
        @sources = [] of Wayland::Protocol::WlDataSource
      end

      private def drags : DragAndDrop
        @drags ||= DragAndDrop.new(@seat, self)
      end

      def start_drag(window : Window, payload : Payload, actions : DragActions, serial : UInt32, icon : Picture?) : Bool
        return false unless (device = @device) && (manager = @seat.app.data_devices)
        drags.start(device, manager, window, payload, actions, serial, icon)
        true
      end

      def forget(window : Window) : Nil
        @drags.try(&.forget(window))
      end

      def attach(manager : Wayland::Protocol::WlDataDeviceManager, seat : Wayland::Protocol::WlSeat, handle : Wayland::QueueHandle(App)) : Nil
        clipboard = self
        children = ->(_opcode : UInt16, offers : Wayland::QueueHandle(App)) : Wayland::ObjectData do
          offers.make_data(Wayland::Protocol::WlDataOffer, Wayland::Protocol::WlDataOffer::Event, nil) do |_, proxy, event, _, _, _|
            clipboard.describe(proxy.id, event)
          end
        end
        @device = manager.get_data_device(seat, handle, children) { |_, _, event, _, _, _| clipboard.handle(event) }
      end

      def supported? : Bool
        !@device.nil?
      end

      def handle(event) : Nil
        return unless @device
        case event
        when Wayland::Protocol::WlDataDevice::Event::DataOffer
          arrive(DataOffer.new(@seat.app, event.id))
        when Wayland::Protocol::WlDataDevice::Event::Selection
          select_offer(event.id.try { |proxy| claim(proxy.id) })
        when Wayland::Protocol::WlDataDevice::Event::Enter
          offer = event.id.try { |proxy| claim(proxy.id) }
          window = @seat.app.window_for(event.surface)
          drags.enter(offer.as?(DataOffer), window, event.serial, event.x, event.y)
        when Wayland::Protocol::WlDataDevice::Event::Motion
          drags.motion(event.time, event.x, event.y)
        when Wayland::Protocol::WlDataDevice::Event::Leave
          drags.leave
        when Wayland::Protocol::WlDataDevice::Event::Drop
          drags.drop
        end
      end

      def describe(id : Wayland::ObjectId, event) : Nil
        offer = @offers[id]?
        offer.handle(event) if offer.is_a?(DataOffer)
      end

      def provide(source : Wayland::Protocol::WlDataSource, payload : Payload, event) : Nil
        case event
        when Wayland::Protocol::WlDataSource::Event::Send
          @seat.app.transfers.write(event.fd, payload, event.mime_type)
        when Wayland::Protocol::WlDataSource::Event::Cancelled
          if index = @sources.index(source)
            # An older source only tells that a newer one of ours took over.
            @copied = nil if index == @sources.size - 1
            @sources.delete_at(index)
            source.destroy
          end
        end
      end

      def destroy : Nil
        @drags.try(&.destroy)
        super
        @sources.each(&.destroy)
        @sources.clear
        if device = @device
          @device = nil
          device.release if device.version >= 2
        end
      end

      private def publish(payload : Payload?, serial : UInt32) : Bool
        return false unless (device = @device) && (manager = @seat.app.data_devices)
        unless payload
          device.set_selection(nil, serial)
          return true
        end

        clipboard = self
        source = manager.create_data_source(@seat.app.handle) do |_, proxy, event, _, _, _|
          clipboard.provide(proxy, payload, event)
        end
        payload.mime_types.each { |type| source.offer(type) }
        # The one before stays until it is cancelled: destroying the current
        # source would empty the clipboard for a moment.
        @sources << source
        device.set_selection(source, serial)
        true
      end
    end

    # :nodoc:
    class PrimaryClipboard < Clipboard
      @device : Wayland::Protocol::ZwpPrimarySelectionDeviceV1? = nil

      def initialize(seat : Seat)
        super(seat)
        @sources = [] of Wayland::Protocol::ZwpPrimarySelectionSourceV1
      end

      def attach(manager : Wayland::Protocol::ZwpPrimarySelectionDeviceManagerV1, seat : Wayland::Protocol::WlSeat, handle : Wayland::QueueHandle(App)) : Nil
        clipboard = self
        children = ->(_opcode : UInt16, offers : Wayland::QueueHandle(App)) : Wayland::ObjectData do
          offers.make_data(Wayland::Protocol::ZwpPrimarySelectionOfferV1, Wayland::Protocol::ZwpPrimarySelectionOfferV1::Event, nil) do |_, proxy, event, _, _, _|
            clipboard.describe(proxy.id, event)
          end
        end
        @device = manager.get_device(seat, handle, children) { |_, _, event, _, _, _| clipboard.handle(event) }
      end

      def supported? : Bool
        !@device.nil?
      end

      def handle(event) : Nil
        return unless @device
        case event
        when Wayland::Protocol::ZwpPrimarySelectionDeviceV1::Event::DataOffer
          arrive(PrimaryOffer.new(@seat.app, event.offer))
        when Wayland::Protocol::ZwpPrimarySelectionDeviceV1::Event::Selection
          select_offer(event.id.try { |proxy| claim(proxy.id) })
        end
      end

      def describe(id : Wayland::ObjectId, event) : Nil
        offer = @offers[id]?
        offer.handle(event) if offer.is_a?(PrimaryOffer)
      end

      def provide(source : Wayland::Protocol::ZwpPrimarySelectionSourceV1, payload : Payload, event) : Nil
        case event
        when Wayland::Protocol::ZwpPrimarySelectionSourceV1::Event::Send
          @seat.app.transfers.write(event.fd, payload, event.mime_type)
        when Wayland::Protocol::ZwpPrimarySelectionSourceV1::Event::Cancelled
          if index = @sources.index(source)
            # An older source only tells that a newer one of ours took over.
            @copied = nil if index == @sources.size - 1
            @sources.delete_at(index)
            source.destroy
          end
        end
      end

      def destroy : Nil
        super
        @sources.each(&.destroy)
        @sources.clear
        @device.try(&.destroy)
        @device = nil
      end

      private def publish(payload : Payload?, serial : UInt32) : Bool
        return false unless (device = @device) && (manager = @seat.app.primary_selections)
        unless payload
          device.set_selection(nil, serial)
          return true
        end

        clipboard = self
        source = manager.create_source(@seat.app.handle) do |_, proxy, event, _, _, _|
          clipboard.provide(proxy, payload, event)
        end
        payload.mime_types.each { |type| source.offer(type) }
        @sources << source
        device.set_selection(source, serial)
        true
      end
    end
  end
end
