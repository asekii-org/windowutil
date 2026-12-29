module WindowUtil
  class Window
    # Raised when the compositor lacks a protocol that a window needs.
    class MissingProtocol < Wayland::Error
      getter interface_name : String

      def initialize(@interface_name : String, reason : String? = nil)
        super("compositor does not support #{@interface_name}#{": #{reason}" if reason}")
      end
    end

    # Raised when a window cannot be opened from the parent it was given.
    class InvalidParent < Wayland::Error
    end

    # Owns the connection, the event loop and every window.
    #
    # An app and its windows belong to one thread. Other fibers on that thread may
    # call `Window#redraw` and `#stop` at any time.
    #
    # ```
    # app = WindowUtil::Window::App.new
    # window = app.window(WindowUtil::Window::Role::Toplevel.new("demo"), size: {800, 500})
    # window.on_draw { |canvas| canvas.fill_rect(20, 20, 100, 40, WindowUtil::Window::Color.new(0xff8800ff)) }
    # app.run
    # app.close
    # ```
    class App
      private F_DUPFD_CLOEXEC = 1030

      getter connection : Wayland::Connection

      # Returns the open windows.
      getter windows = [] of Window

      # The open menus, each opened from the one before it.
      @menus = [] of Window

      # Returns the connected seats, each a set of input devices used together.
      getter seats = [] of Seat
      # Returns the connected outputs. The list changes as outputs come and go.
      getter outputs = [] of Output
      # The longest time between two presses of a double click.
      property double_click_time : Time::Span = 400.milliseconds

      getter? closed = false

      @lock_manager : Wayland::Protocol::ExtSessionLockManagerV1?
      @xdg_outputs : Wayland::Protocol::ZxdgOutputManagerV1?
      @lock : Lock? = nil
      # Whether an unlock request may not have reached the compositor yet.
      @unlocked = false
      @closer : Fiber? = nil

      # :nodoc:
      getter handle : Wayland::QueueHandle(App)
      # :nodoc:
      getter compositor : Wayland::Protocol::WlCompositor
      # :nodoc:
      getter shm : Wayland::Protocol::WlShm
      # :nodoc:
      getter wm_base : Wayland::Protocol::XdgWmBase
      # :nodoc:
      getter viewporter : Wayland::Protocol::WpViewporter?
      # :nodoc:
      getter fractional_scales : Wayland::Protocol::WpFractionalScaleManagerV1?
      # :nodoc:
      getter decorations : Wayland::Protocol::ZxdgDecorationManagerV1?
      # :nodoc:
      getter subcompositor : Wayland::Protocol::WlSubcompositor?
      # :nodoc:
      getter background_effects : Wayland::Protocol::ExtBackgroundEffectManagerV1?
      # :nodoc:
      getter kde_blur : Wayland::Protocol::OrgKdeKwinBlurManager?
      # :nodoc:
      getter icons : IconManager?
      # :nodoc:
      getter cursor_shapes : Wayland::Protocol::WpCursorShapeManagerV1?
      # :nodoc:
      getter dialogs : Wayland::Protocol::XdgWmDialogV1?
      # :nodoc:
      getter layer_shell : Wayland::Protocol::ZwlrLayerShellV1?

      # :nodoc:
      getter activation : Activation?

      # :nodoc:
      getter pointer_constraints : Wayland::Protocol::ZwpPointerConstraintsV1?

      # :nodoc:
      getter pointer_gestures : Wayland::Protocol::ZwpPointerGesturesV1?

      # :nodoc:
      getter relative_pointers : Wayland::Protocol::ZwpRelativePointerManagerV1?

      # :nodoc:
      getter tablets : Wayland::Protocol::ZwpTabletManagerV2? = nil

      # :nodoc:
      getter text_inputs : Wayland::Protocol::ZwpTextInputManagerV3?
      # :nodoc:
      getter data_devices : Wayland::Protocol::WlDataDeviceManager?
      # :nodoc:
      getter primary_selections : Wayland::Protocol::ZwpPrimarySelectionDeviceManagerV1?
      # :nodoc:
      getter(transfers : Transfers) { Transfers.new(self) }
      # :nodoc:
      getter(watches : Watches) { Watches.new(self) }
      # :nodoc:
      getter(cursor_themes : CursorThemes) { CursorThemes.new(self) }
      # :nodoc:
      # Whether the compositor blurs at the moment; it may change its mind.
      getter? blur = false

      # The newest wl_seat version whose events are all handled.
      private SEAT_VERSION   = 11_u32
      private OUTPUT_VERSION =  4_u32

      @presses = 0_u64
      @startup_token : String?
      @globals : Wayland::GlobalList
      @queue : Wayland::EventQueue(App)

      # Connects to the compositor, or takes ownership of *connection*.
      # Raises `MissingProtocol` when a required protocol is not available.
      #
      # Pens and other tablet tools report `Event::Tablet` events. Pass false for
      # *tablets* to leave them to the compositor, which may then have them act
      # as a pointer.
      #
      # Takes `XDG_ACTIVATION_TOKEN` out of the environment. The first toplevel
      # window uses it to get the focus from the program that started this one.
      def initialize(@connection : Wayland::Connection = Wayland::Connection.connect_to_env, *, tablets : Bool = true)
        @globals, @queue = Wayland.registry_queue_init(App, @connection) do |app, _, event, _, _, _|
          case event
          when Wayland::Protocol::WlRegistry::Event::Global
            app.add_global(Wayland::Global.new(event.name, event.interface, event.version))
          when Wayland::Protocol::WlRegistry::Event::GlobalRemove
            app.remove_global(event.name)
          end
        end
        @handle = @queue.handle
        @wake = Channel(Nil).new(1)
        @watch = Channel(Bool).new(1)
        @wake_lock = Mutex.new
        @watching = false
        @running = false
        @idle = false
        @stopped = false

        # The event loop keeps state per descriptor, so it gets its own duplicate.
        fd = LibC.fcntl(@connection.poll_fd, F_DUPFD_CLOEXEC, 0)
        raise Wayland::IOError.new(Errno.value) if fd < 0
        @socket = IO::FileDescriptor.new(handle: fd, close_on_finalize: true)

        @compositor = App.require_global("wl_compositor") { @globals.bind(Wayland::Protocol::WlCompositor, 4..6, Wayland::NoopData.new) }
        @shm = App.require_global("wl_shm") { @globals.bind(Wayland::Protocol::WlShm, 1..1, Wayland::NoopData.new) }
        @wm_base = App.require_global("xdg_wm_base") do
          @globals.bind(Wayland::Protocol::XdgWmBase, 1..7, @handle) do |_, base, event, _, _, _|
            base.pong(event.serial) if event.is_a?(Wayland::Protocol::XdgWmBase::Event::Ping)
          end
        end
        @viewporter = App.optional_global { @globals.bind(Wayland::Protocol::WpViewporter, 1..1, Wayland::NoopData.new) }
        @fractional_scales = App.optional_global { @globals.bind(Wayland::Protocol::WpFractionalScaleManagerV1, 1..1, Wayland::NoopData.new) }
        @decorations = App.optional_global { @globals.bind(Wayland::Protocol::ZxdgDecorationManagerV1, 1..1, Wayland::NoopData.new) }
        @subcompositor = App.optional_global { @globals.bind(Wayland::Protocol::WlSubcompositor, 1..1, Wayland::NoopData.new) }
        @background_effects = App.optional_global do
          @globals.bind(Wayland::Protocol::ExtBackgroundEffectManagerV1, 1..1, @handle) do |_, _, event, _, _, _|
            if event.is_a?(Wayland::Protocol::ExtBackgroundEffectManagerV1::Event::Capabilities)
              # Raw bits: `WEnum#value` is nil as soon as one flag is unknown.
              @blur = event.flags.raw.bits_set?(Wayland::Protocol::ExtBackgroundEffectManagerV1::Capability::Blur.value)
              @windows.each(&.redraw)
            end
          end
        end
        unless @background_effects
          @kde_blur = App.optional_global { @globals.bind(Wayland::Protocol::OrgKdeKwinBlurManager, 1..1, Wayland::NoopData.new) }
          @blur = !@kde_blur.nil?
        end
        @cursor_shapes = App.optional_global { @globals.bind(Wayland::Protocol::WpCursorShapeManagerV1, 1..2, Wayland::NoopData.new) }
        @dialogs = App.optional_global { @globals.bind(Wayland::Protocol::XdgWmDialogV1, 1..1, Wayland::NoopData.new) }
        @layer_shell = App.optional_global { @globals.bind(Wayland::Protocol::ZwlrLayerShellV1, 1..5, Wayland::NoopData.new) }
        @lock_manager = App.optional_global { @globals.bind(Wayland::Protocol::ExtSessionLockManagerV1, 1..1, Wayland::NoopData.new) }
        @xdg_outputs = App.optional_global { @globals.bind(Wayland::Protocol::ZxdgOutputManagerV1, 1..3, Wayland::NoopData.new) }
        @pointer_constraints = App.optional_global { @globals.bind(Wayland::Protocol::ZwpPointerConstraintsV1, 1..1, Wayland::NoopData.new) }
        @pointer_gestures = App.optional_global { @globals.bind(Wayland::Protocol::ZwpPointerGesturesV1, 1..3, Wayland::NoopData.new) }
        @relative_pointers = App.optional_global { @globals.bind(Wayland::Protocol::ZwpRelativePointerManagerV1, 1..1, Wayland::NoopData.new) }
        @tablets = App.optional_global { @globals.bind(Wayland::Protocol::ZwpTabletManagerV2, 1..2, Wayland::NoopData.new) } if tablets
        @text_inputs = App.optional_global { @globals.bind(Wayland::Protocol::ZwpTextInputManagerV3, 1..1, Wayland::NoopData.new) }
        @data_devices = App.optional_global { @globals.bind(Wayland::Protocol::WlDataDeviceManager, 1..3, Wayland::NoopData.new) }
        @primary_selections = App.optional_global { @globals.bind(Wayland::Protocol::ZwpPrimarySelectionDeviceManagerV1, 1..1, Wayland::NoopData.new) }
        if manager = App.optional_global { @globals.bind(Wayland::Protocol::XdgActivationV1, 1..1, Wayland::NoopData.new) }
          @activation = Activation.new(self, manager)
        end
        icons = App.optional_global do
          @globals.bind(Wayland::Protocol::XdgToplevelIconManagerV1, 1..1, @handle) do |app, _, event, _, _, _|
            app.icons.try(&.handle(event))
          end
        end
        @icons = IconManager.new(self, icons) if icons
        @startup_token = Activation.take_startup_token

        @globals.contents.clone_list.each { |global| add_global(global) }
      end

      # :nodoc:
      def self.require_global(name : String, &)
        yield
      rescue Wayland::BindError::NotPresent
        raise MissingProtocol.new(name)
      rescue error : Wayland::BindError::UnsupportedVersion
        raise MissingProtocol.new(name, error.message)
      end

      # :nodoc:
      def self.optional_global(&)
        yield
      rescue Wayland::BindError
        nil
      end

      # Opens a window. *size* is the logical size used while the compositor
      # leaves the choice to the window.
      def window(role : Role::Any = Role::Toplevel.new, *, size : {Int32, Int32} = {640, 480}, style : Style = Style.new) : Window
        check_open
        open_window(role, size, style)
      end

      # Opens a window even while the app closes, which a lock needs for an
      # output that appears before its unlock is confirmed.
      # :nodoc:
      def open_window(role : Role::Any, size : {Int32, Int32}, style : Style) : Window
        check_parent(role)
        if menu = role.as?(Role::Popup).try(&.grab?)
          dismiss_menus(above: role.parent.try(&.host.first))
          # A handler of the dismissed menus may have closed the parent.
          check_parent(role)
        end
        window = Window.new(self, role, size, style)
        @windows << window
        if role.is_a?(Role::Toplevel) && (token = @startup_token)
          @startup_token = nil
          window.activate(token)
        end
        @menus << window if menu
        wake
        window
      end

      # Returns the raw `wl_display*` for Vulkan or EGL, valid until `#close`.
      def display_ptr : Void*
        closed? ? Pointer(Void).null : @connection.backend.display_ptr.as(Void*)
      end

      # Runs until `#stop` is called or the last window closes. Other fibers keep
      # running while the app waits for events.
      def run : Nil
        check_open
        raise Wayland::Error.new("app is already running") if @running
        @running = true
        @stopped = false
        begin
          while turn
          end
        ensure
          @running = false
          @stopped = false
        end
        # The program may exit next, so a close by another fiber goes first.
        await_close
      end

      # Runs one turn of the loop, for programs with a main loop of their own:
      # draws what changed, waits up to *timeout* for something to happen and
      # handles it. Without a *timeout* it waits as long as it takes. It may
      # return early with nothing handled.
      #
      # Returns false when `#run` would return: after `#stop`, after `#close`, or
      # when the last window is closed. With *idle* it goes on without windows.
      #
      # ```
      # while app.step(16.milliseconds)
      #   simulate
      # end
      # ```
      def step(timeout : Time::Span? = nil, *, idle : Bool = false) : Bool
        raise Wayland::Error.new("app is already running") if @running
        # Stopped since the previous step.
        if @stopped
          @stopped = false
          return false
        end
        deadline = timeout.try { |span| App.now + span }
        @running = true
        @idle = idle
        begin
          more = present && begin
            wait(deadline)
            receive
            process
          end
        ensure
          @running = @idle = false
        end
        @stopped = false unless more
        await_close unless more
        more
      end

      # Returns when the app next has work of its own, such as a key repeat or the
      # next picture of an animated cursor, or nil if it only waits for events.
      #
      # A program that waits by itself between calls of `#step` should wait no
      # longer than this. The time is on the clock of `Time.instant`. While clipboard
      # or drag content is on its way, this is only a few milliseconds ahead.
      def deadline : Time::Instant?
        return next_due unless @transfers.try(&.deadline)
        # The program cannot see when the pipes are ready, so it has to look often.
        turn = App.now + TRANSFER_TURN
        (due = next_due) ? Math.min(due, turn) : turn
      end

      # Makes `#run` return after the current turn, or the current or next `#step`
      # return false.
      def stop : Nil
        @stopped = true
        @running = false
        wake
      end

      # Calls the block on the loop whenever *fd* is ready, until `#unwatch`. The
      # block gets what *fd* is ready for, and is called again on the next turn
      # while that lasts: read what there is, and unwatch on `Ready::Hangup`.
      #
      # An *fd* has one watch; watching it again replaces that. The app never
      # closes *fd*. Unwatch it before you close it. *ready* must include
      # `Ready::Read` or `Ready::Write`. Regular files can't be watched.
      #
      # ```
      # app.watch(socket.fd) do |ready|
      #   ready.hangup? ? app.unwatch(socket.fd) : receive(socket)
      # end
      # ```
      def watch(fd : Int32, ready : Ready = Ready::Read, &block : Ready ->) : Nil
        check_open
        raise ArgumentError.new("watch needs Ready::Read or Ready::Write") unless ready.read? || ready.write?
        watches.add(fd, ready, block)
        wake
      end

      # Stops watching *fd*. Does nothing when it isn't watched.
      def unwatch(fd : Int32) : Nil
        @watches.try(&.remove(fd))
      end

      # Closes every window and the connection. Does nothing when closed.
      def close : Nil
        await_close
        return if closed? || @closer
        @closer = Fiber.current
        wake
        begin
          teardown
        ensure
          @closer = nil
        end
      end

      private def teardown : Nil
        # An unlock that waits for the lock's confirmation is still owed.
        finish_unlock
        @windows.reverse.each(&.close)
        # Disconnecting before the compositor has read the unlock would leave
        # the session locked.
        settle if @unlocked || activating?
        abandoned = @activation.try(&.abandon)
        @closed = true
        @running = false
        wake
        @watch.close
        transfers.close
        @watches.try(&.close)
        close_wake_pipe
        @seats.each(&.destroy)
        @seats.clear
        @cursor_themes.try(&.destroy)
        @outputs.each(&.destroy)
        @outputs.clear
        begin
          @connection.flush
        rescue Wayland::WaylandError
          # The compositor is gone or not reading; closing cleans up either way.
        end
        @socket.close
        @globals.destroy
        @queue.close
        @connection.close
        # Whoever waits for a token still gets to go on without one.
        abandoned.try(&.each(&.call(nil)))
      end

      # :nodoc:
      def wake : Nil
        select
        when @wake.send(nil)
        else
        end
        # After the channel, which `#block` looks at once the pipe exists.
        @wake_lock.synchronize do
          @wake_pipe.try { |_, writer| LibC.write(writer.fd, Bytes[0], 1) }
        end
      end

      # :nodoc:
      # Dismisses the open menus when a press lands outside them.
      def pressed(window : Window) : Nil
        dismiss_menus unless @menus.includes?(window.host.first)
      end

      # :nodoc:
      # Returns the serial of the latest press, even if its window has closed since.
      def latest_serial : {Seat, UInt32}?
        return unless seat = @seats.max_by?(&.last_order)
        seat.last_serial.try { |serial| {seat, serial} }
      end

      # :nodoc:
      # Returns the latest press on any window, held or not.
      def latest_press : {Seat, Press}?
        latest = nil
        @seats.each do |seat|
          next unless press = seat.last_press
          latest = {seat, press} if latest.nil? || press.order > latest[1].order
        end
        latest
      end

      # :nodoc:
      def each_window(& : Window ->) : Nil
        @windows.dup.each { |window| yield window }
      end

      # :nodoc:
      def forget(window : Window) : Nil
        @windows.delete(window)
        @menus.delete(window)
        @seats.each(&.forget(window))
        wake
      end

      # :nodoc:
      def output_for(proxy : Wayland::Protocol::WlOutput) : Output?
        @outputs.find { |output| output.proxy.try(&.id) == proxy.id }
      end

      # :nodoc:
      def window_for(surface : Wayland::Protocol::WlSurface) : Window?
        @windows.find { |window| window.surface.id == surface.id }
      end

      # :nodoc:
      # Orders presses across seats, whose serials and clocks are unrelated.
      def next_press : UInt64
        @presses += 1
      end

      # Locks the session and opens a window on every output, also on those
      # connected later. The block sets up each window.
      #
      # The session stays locked until `Lock#unlock`. Raises `MissingProtocol` if
      # the compositor offers no session lock.
      #
      # ```
      # app.lock do |window, lock|
      #   window.on_event do |event|
      #     lock.unlock if event.is_a?(WindowUtil::Window::Event::KeyPressed) && event.key.escape?
      #   end
      # end
      # ```
      def lock(style : Style = Style.new, &setup : Window, Lock ->) : Lock
        start_lock(style, setup)
      end

      # Locks the session without opening windows; `Lock#cover` opens the one of
      # an output. The compositor hides outputs without a window.
      #
      # Raises `MissingProtocol` if the compositor offers no session lock.
      def lock(style : Style = Style.new) : Lock
        start_lock(style, nil)
      end

      # Returns whether the compositor offers session locks, which `#lock` needs.
      def can_lock? : Bool
        !@lock_manager.nil?
      end

      private def start_lock(style : Style, setup : Proc(Window, Lock, Nil)?) : Lock
        check_open
        raise Wayland::Error.new("the app already holds a session lock") if @lock
        manager = @lock_manager || raise MissingProtocol.new("ext_session_lock_manager_v1")
        lock = @lock = Lock.new(self, style, setup)
        lock.start(manager)
        wake
        lock
      end

      # :nodoc:
      def unlocked : Nil
        @unlocked = true
        wake
      end

      # :nodoc:
      def lock_finished(lock : Lock) : Nil
        @lock = nil if lock.same?(@lock)
        wake
      end

      # :nodoc:
      def add_global(global : Wayland::Global) : Nil
        add_seat(global)
        add_output(global)
      end

      # :nodoc:
      def remove_global(name : UInt32) : Nil
        remove_seat(name)
        remove_output(name)
      end

      # :nodoc:
      def add_output(global : Wayland::Global) : Nil
        return unless global.interface == "wl_output"
        output = Output.new(global.name)
        output.bind(@globals.registry, Math.min(global.version, OUTPUT_VERSION), @handle)
        @xdg_outputs.try { |manager| output.track(manager, @handle) }
        @outputs << output
        @lock.try(&.add(output))
      end

      # :nodoc:
      def remove_output(name : UInt32) : Nil
        return unless index = @outputs.index { |output| output.global == name }
        output = @outputs.delete_at(index)
        each_window(&.drop_output(output))
        @lock.try(&.remove(output))
        output.destroy
      end

      # :nodoc:
      def add_seat(global : Wayland::Global) : Nil
        return unless global.interface == "wl_seat"
        seat = Seat.new(self, global.name)
        seat.bind(@globals.registry, Math.min(global.version, SEAT_VERSION), @handle)
        @seats << seat
      end

      # :nodoc:
      def remove_seat(name : UInt32) : Nil
        return unless seat = @seats.find { |candidate| candidate.global == name }
        @seats.delete(seat)
        seat.destroy
      end

      # :nodoc:
      def self.now : Time::Instant
        Time.instant
      end

      # Every menu is the child of the one before it, so dismissing one also
      # dismisses the menus after it.
      private def dismiss_menus(above parent : Window? = nil) : Nil
        kept = parent.try { |window| @menus.index(window) }
        @menus[kept ? kept + 1 : 0]?.try(&.dismiss)
      end

      private def check_parent(role : Role::Any) : Nil
        check_globals(role)
        above = role.is_a?(Role::Toplevel) ? role.above : nil
        return unless parent = role.parent || above
        raise InvalidParent.new("parent window is closed") if parent.closed?
        raise InvalidParent.new("parent window belongs to another app") unless parent.app.same?(self)
        if above && !above.role.is_a?(Role::Toplevel | Role::Dialog)
          raise InvalidParent.new("parent window is not a toplevel or dialog")
        end
        return unless role.is_a?(Role::Popup)
        host = parent.host.first
        raise InvalidParent.new("a popup cannot open from a lock screen") if host.role.is_a?(Role::LockScreen)
        raise InvalidParent.new("parent window is not on screen yet") unless host.configured?
        if role.grab? && (popup = host.role).is_a?(Role::Popup) && !popup.grab?
          raise InvalidParent.new("a menu cannot open from a popup that is not a menu")
        end
      end

      # Raises before a surface exists, so that a failed window leaves nothing behind.
      private def check_globals(role : Role::Any) : Nil
        case role
        when Role::Layer
          raise MissingProtocol.new("zwlr_layer_shell_v1") unless @layer_shell
          raise Wayland::Error.new("output is disconnected") if role.output.try { |output| !output.connected? }
        when Role::Subsurface
          raise MissingProtocol.new("wl_subcompositor") unless @subcompositor
        end
      end

      # How long a closing app waits for the compositor to answer.
      private SETTLE_LIMIT  = 1.second
      private SETTLE_STEP   = 1.millisecond
      private TRANSFER_TURN = 10.milliseconds
      private UNLOCK_LIMIT  = 3.seconds

      private def check_open : Nil
        raise Wayland::Error.new("app is closed") if closed? || @closer
      end

      # Waits while another fiber closes the app.
      private def await_close : Nil
        while (closer = @closer) && closer != Fiber.current
          sleep SETTLE_STEP
        end
      end

      # Keeps the lock's windows going until the compositor has confirmed or
      # refused the lock, because only a confirmed lock can be unlocked.
      private def finish_unlock : Nil
        deadline = App.now + UNLOCK_LIMIT
        while @lock.try(&.unlocking?) && App.now < deadline
          @queue.dispatch_pending(self)
          @windows.dup.each(&.update)
          flush
          next unless guard = @queue.prepare_read
          if readable?
            read(guard)
          else
            guard.close
            sleep SETTLE_STEP
          end
        end
      rescue Wayland::WaylandError
      end

      # Waits until the compositor has handled every request so far, and
      # dispatches what it sent. Other fibers keep running, and a compositor that
      # does not answer or is gone ends the wait.
      private def settle : Nil
        done = Wayland::SyncData.new
        @connection.display.sync(done)
        deadline = App.now + SETTLE_LIMIT
        until done.done? || App.now > deadline
          flush
          if guard = @connection.prepare_read
            if readable?
              read(guard)
            else
              guard.close
              sleep SETTLE_STEP
            end
          else
            @connection.backend.dispatch_inner_queue
          end
        end
        @queue.dispatch_pending(self)
      rescue Wayland::WaylandError
      end

      private def activating? : Bool
        @activation.try(&.pending?) || false
      end

      # One loop turn. Returns false when the loop is done.
      private def turn : Bool
        return false unless process
        wait
        true
      end

      # Handles what arrived and shows the result. Returns false when the loop is
      # done.
      private def process : Bool
        # Handlers and other fibers may close the app at any of these steps.
        return false if closed? || @closer
        @queue.dispatch_pending(self)
        @watches.try(&.deliver)
        @transfers.try(&.expire)
        present
      end

      private def present : Bool
        return false if closed? || @closer
        @windows.dup.each(&.update)
        return false if closed? || @closer
        flush
        return false if closed? || @closer || !@running
        @idle || !@windows.empty? || !@lock.nil? || activating?
      end

      # Waits until there may be something to handle, at most until *deadline*.
      private def wait(deadline : Time::Instant? = nil) : Nil
        # Nil means events arrived in the meantime: dispatch them first.
        return unless guard = @queue.prepare_read
        if readable?
          read(guard)
        else
          # Never wait while holding the guard: Vulkan and EGL read the same
          # display and would wait for this fiber forever.
          guard.close
          # Only with nothing left to read: after a stall the release that ends a
          # repeat may still be on the socket.
          park(deadline) unless run_due
        end
      end

      # Reads what is on the socket without waiting.
      private def receive : Nil
        return if closed? || @closer
        return unless guard = @queue.prepare_read
        readable? ? read(guard) : guard.close
      end

      private def run_due : Bool
        now = App.now
        moved = false
        @seats.dup.each { |seat| moved = true if seat.run_due(now) }
        moved
      end

      private def readable? : Bool
        poll = Wayland::LibPoll::PollFd.new
        poll.fd = @socket.fd
        poll.events = 1_i16 # POLLIN
        # Errors and hangups count too; reading then reports them.
        Wayland::LibPoll.poll(pointerof(poll), 1, 0) > 0
      end

      private def read(guard : Wayland::ReadEventsGuard) : Nil
        guard.read
      rescue error : Wayland::IOError
        raise error unless error.errno.in?(Errno::EAGAIN, Errno::EINTR)
      end

      private def flush : Nil
        loop do
          return @connection.flush
        rescue error : Wayland::IOError
          case error.errno
          when .eagain? then Crystal::EventLoop.current.wait_writable(@socket)
          when .eintr?  then next
          when .epipe?  then return # Reading reports the protocol error behind it.
          else               raise error
          end
        end
      end

      private def next_due : Time::Instant?
        seats = @seats.compact_map(&.deadline).min?
        transfers = @transfers.try(&.deadline)
        seats && transfers ? Math.min(seats, transfers) : seats || transfers
      end

      # Waits for `#wake`, for the next key repeat, for *limit*, for a watch, or for
      # the socket, which one watcher fiber observes.
      private def park(limit : Time::Instant?) : Nil
        deadline = next_due
        deadline = deadline ? Math.min(deadline, limit) : limit if limit
        return block(deadline) if own_thread?
        unless @watching
          @watching = true
          start_watcher
          @watch.send(true)
        end
        # A watch that stays ready must not starve the other fibers.
        return Fiber.yield if @watches.try(&.arm)
        if deadline
          select
          when @wake.receive
          when timeout(Math.max(deadline - App.now, Time::Span.zero))
          end
        else
          @wake.receive
        end
      end

      # Returns whether no other fiber can run on this thread. Fibers spawned here
      # would then depend on another context, which may be blocked.
      private def own_thread? : Bool
        {% if Fiber.has_constant?(:ExecutionContext) %}
          Fiber::ExecutionContext.current.is_a?(Fiber::ExecutionContext::Isolated)
        {% else %}
          false
        {% end %}
      end

      @wake_pipe : {::IO::FileDescriptor, ::IO::FileDescriptor}?

      # Waits like `#park`, but by blocking the thread.
      private def block(deadline : Time::Instant?) : Nil
        reader = wake_pipe[0]
        select
        when @wake.receive
          return
        else
        end
        polls = [@socket.fd, reader.fd].map { |fd| Wayland::LibPoll::PollFd.new(fd: fd, events: 1_i16) }
        @watches.try(&.collect(polls))
        wait = -1
        if deadline
          left = (deadline - App.now).total_milliseconds.ceil
          wait = left.clamp(0, Int32::MAX).to_i
        end
        Wayland::LibPoll.poll(polls.to_unsafe, polls.size, wait)
        bytes = uninitialized UInt8[64]
        while LibC.read(reader.fd, bytes, bytes.size) == bytes.size
        end
      end

      private def wake_pipe : {::IO::FileDescriptor, ::IO::FileDescriptor}
        @wake_lock.synchronize do
          @wake_pipe ||= ::IO.pipe(read_blocking: false, write_blocking: false)
        end
      end

      private def close_wake_pipe : Nil
        @wake_lock.synchronize do
          @wake_pipe.try(&.each(&.close))
          @wake_pipe = nil
        end
      end

      @watcher : Fiber?

      private def start_watcher : Nil
        @watcher ||= spawn(name: "wayland-app") do
          while @watch.receive?
            begin
              Crystal::EventLoop.current.wait_readable(@socket)
            rescue ::IO::Error
              break
            end
            @watching = false
            wake
          end
        end
      end
    end
  end
end
