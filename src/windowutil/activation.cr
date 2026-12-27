module WindowUtil
  class Window
    # :nodoc:
    #
    # Requests activation tokens and hands each to its block. Requests belong to
    # the app, not to a window: a launcher often closes its window before the
    # token arrives.
    class Activation
      # Where a launcher leaves the token for the program it starts.
      VARIABLE = "XDG_ACTIVATION_TOKEN"

      private record Pending, token : Wayland::Protocol::XdgActivationTokenV1, block : String? ->

      # Takes the token this process was started with. It is good for one use, so
      # programs started from here must not inherit it.
      def self.take_startup_token : String?
        ENV.delete(VARIABLE).presence
      end

      def initialize(@app : App, @manager : Wayland::Protocol::XdgActivationV1)
        @pending = [] of Pending
      end

      def pending? : Bool
        !@pending.empty?
      end

      # A nil *serial* asks for a token that proves no user input, which the
      # compositor answers with a hint instead of the focus.
      def request(surface : Wayland::Protocol::WlSurface?, serial : {Seat, UInt32}?, app_id : String?, &block : String? ->) : Nil
        token = @manager.get_activation_token(@app.handle) do |_, proxy, event, _, _, _|
          finish(proxy, event.token) if event.is_a?(Wayland::Protocol::XdgActivationTokenV1::Event::Done)
        end
        if serial
          seat, number = serial
          token.set_serial(number, seat.proxy)
        end
        token.set_app_id(app_id) if app_id
        token.set_surface(surface) if surface
        token.commit
        @pending << Pending.new(token, block)
        @app.wake
      end

      def activate(token : String, surface : Wayland::Protocol::WlSurface) : Nil
        @manager.activate(token, surface)
        @app.wake
      end

      # Destroys the unanswered requests and returns their blocks.
      def abandon : Array(String? ->)
        blocks = @pending.map(&.block)
        @pending.each(&.token.destroy)
        @pending.clear
        blocks
      end

      private def finish(proxy : Wayland::Protocol::XdgActivationTokenV1, token : String) : Nil
        return unless index = @pending.index { |pending| pending.token.id == proxy.id }
        pending = @pending.delete_at(index)
        pending.token.destroy
        pending.block.call(token.presence)
      end
    end
  end
end
