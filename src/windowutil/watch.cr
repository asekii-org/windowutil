module WindowUtil
  class Window
    # What a watched file descriptor is ready for, see `App#watch`.
    @[Flags]
    enum Ready
      # There is data to read.
      Read
      # There is room to write.
      Write
      # The other end closed or failed. Reported even when not asked for.
      Hangup
    end

    # :nodoc:
    # File descriptors observed by the loop. Polling decides what is ready, so
    # watches are level-triggered; the fibers only wake a parked loop.
    class Watches
      @entries = {} of Int32 => Watch

      def initialize(@app : App)
      end

      def add(fd : Int32, ready : Ready, block : Ready ->) : Nil
        watch = Watch.new(@app, fd, ready, block)
        remove(fd)
        @entries[fd] = watch
      end

      def remove(fd : Int32) : Nil
        @entries.delete(fd).try(&.close)
      end

      def close : Nil
        watches = @entries.values
        @entries.clear
        watches.each(&.close)
      end

      # Calls the block of every ready watch. Blocks may add and remove watches or
      # drain another watch's descriptor, so each is checked right before its call.
      def deliver : Nil
        return if @entries.empty?
        @entries.values.each do |watch|
          next if watch.closed?
          ready = watch.poll
          watch.block.call(ready) unless ready.none?
        end
      end

      # Lets the watches wake the loop. Returns whether one is ready already, in
      # which case the loop must not park: the event loop reports changes only.
      def arm : Bool
        @entries.each_value(&.arm)
        @entries.any? { |_, watch| !watch.poll.none? }
      end

      # Adds what the watches wait for to *polls*.
      def collect(polls : Array(Wayland::LibPoll::PollFd)) : Nil
        @entries.each_value { |watch| polls << watch.request }
      end
    end

    # :nodoc:
    class Watch
      private F_DUPFD_CLOEXEC = 1030
      private POLLIN          =    1
      private POLLOUT         =    4
      private POLLHANGUP      = 0x38 # POLLERR, POLLHUP and POLLNVAL

      getter block : Ready ->
      getter? closed = false

      @reader : Waker?
      @writer : Waker?

      def initialize(app : App, fd : Int32, ready : Ready, @block : Ready ->)
        # The event loop keeps state per descriptor, so it gets one of its own.
        own = LibC.fcntl(fd, F_DUPFD_CLOEXEC, 0)
        raise Wayland::IOError.new(Errno.value) if own < 0
        @io = ::IO::FileDescriptor.new(handle: own, close_on_finalize: true)
        @events = 0_i16
        if ready.read?
          @events |= POLLIN
          @reader = Waker.new(app, @io, write: false)
        end
        if ready.write?
          @events |= POLLOUT
          @writer = Waker.new(app, @io, write: true)
        end
      end

      def request : Wayland::LibPoll::PollFd
        Wayland::LibPoll::PollFd.new(fd: @io.fd, events: @events)
      end

      def poll : Ready
        poll = request
        ready = Ready::None
        return ready unless Wayland::LibPoll.poll(pointerof(poll), 1, 0) > 0
        ready |= Ready::Read if poll.revents.bits_set?(POLLIN)
        ready |= Ready::Write if poll.revents.bits_set?(POLLOUT)
        ready |= Ready::Hangup if poll.revents & POLLHANGUP != 0
        ready
      end

      def arm : Nil
        @reader.try(&.arm)
        @writer.try(&.arm)
      end

      def close : Nil
        return if @closed
        @closed = true
        @reader.try(&.close)
        @writer.try(&.close)
        @io.close
      end
    end

    # :nodoc:
    # Wakes the loop once per `#arm` when the descriptor becomes ready.
    class Waker
      @gate = Channel(Bool).new(1)
      @waiting = false
      @fiber : Fiber?

      def initialize(@app : App, @io : ::IO::FileDescriptor, @write : Bool)
      end

      def arm : Nil
        return if @waiting
        @waiting = true
        @fiber ||= spawn(name: "wayland-watch") { observe }
        @gate.send(true)
      end

      def close : Nil
        @gate.close
      end

      private def observe : Nil
        while @gate.receive?
          begin
            if @write
              Crystal::EventLoop.current.wait_writable(@io)
            else
              Crystal::EventLoop.current.wait_readable(@io)
            end
          rescue error : ::IO::Error
            return if @gate.closed?
            raise error
          end
          @waiting = false
          @app.wake
        end
      end
    end
  end
end
