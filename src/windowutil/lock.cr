module WindowUtil
  class Window
    # A lock of the user's session, with at most one window on every output.
    #
    # The session stays locked until `#unlock`, also if the app closes or
    # crashes before that.
    class Lock
      # Returns whether the compositor has locked the session.
      getter? locked = false
      # Returns whether the lock is over, by `#unlock` or by the compositor.
      getter? finished = false

      @proxy : Wayland::Protocol::ExtSessionLockV1? = nil
      @unlocking = false
      @windows = {} of Output => Window
      @on_lock : Proc(Nil)? = nil
      @on_finish : Proc(Nil)? = nil

      # :nodoc:
      def initialize(@app : App, @style : Style, @setup : Proc(Window, Lock, Nil)?)
      end

      # Runs the block once the session is locked.
      def on_lock(&block : ->) : Nil
        @on_lock = block
      end

      # Runs the block when the lock is over. The compositor also ends it when
      # it refuses the lock, for example because another program holds one.
      def on_finish(&block : ->) : Nil
        @on_finish = block
      end

      # Opens the window that covers *output* and returns it.
      #
      # Only needed for a lock started without a block. Raises `Wayland::Error` when the
      # lock is over, or when *output* is disconnected or already covered.
      def cover(output : Output, style : Style = @style) : Window
        raise Wayland::Error.new("session lock is over") if finished?
        raise Wayland::Error.new("output is disconnected") unless output.connected?
        if @windows[output]?.try { |window| !window.closed? }
          raise Wayland::Error.new("output already has a lock window")
        end
        @windows[output] = @app.open_window(Role::LockScreen.new(self, output), {1, 1}, style)
      end

      # Unlocks the session and closes the lock's windows. Before the
      # compositor has confirmed the lock, this happens on confirmation.
      def unlock : Nil
        return if finished? || @app.closed?
        @unlocking = true
        return unless locked?
        @proxy.try(&.unlock_and_destroy)
        @app.unlocked
        finish(&.close)
      end

      # :nodoc:
      def start(manager : Wayland::Protocol::ExtSessionLockManagerV1) : Nil
        @proxy = manager.lock(@app.handle) do |_, proxy, event|
          case event
          when Wayland::Protocol::ExtSessionLockV1::Event::Locked
            @locked = true
            @on_lock.try(&.call)
            unlock if @unlocking
          when Wayland::Protocol::ExtSessionLockV1::Event::Finished
            unless finished?
              locked? ? proxy.unlock_and_destroy : proxy.destroy
              finish(&.dismiss)
            end
          end
        end
        @app.outputs.each { |output| add(output) }
      end

      # :nodoc:
      def unlocking? : Bool
        @unlocking
      end

      # :nodoc:
      def add(output : Output) : Nil
        return if finished?
        return unless setup = @setup
        setup.call(cover(output), self)
      end

      # :nodoc:
      def remove(output : Output) : Nil
        @windows.delete(output).try(&.dismiss)
      end

      # :nodoc:
      def surface(surface : Wayland::Protocol::WlSurface, output : Output, &block : Wayland::Protocol::ExtSessionLockSurfaceV1::Event::Configure ->) : Wayland::Protocol::ExtSessionLockSurfaceV1
        lock = @proxy || raise Wayland::Error.new("session lock is over")
        screen = output.proxy || raise Wayland::Error.new("output is disconnected")
        lock.get_lock_surface(surface, screen, @app.handle) do |_, _, event|
          block.call(event) if event.is_a?(Wayland::Protocol::ExtSessionLockSurfaceV1::Event::Configure)
        end
      end

      private def finish(& : Window ->) : Nil
        @finished = true
        @locked = false
        @proxy = nil
        windows = @windows.values
        @windows.clear
        windows.each { |window| yield window }
        @app.lock_finished(self)
        @on_finish.try(&.call)
      end
    end
  end
end
