module WindowUtil
  # A surface without decoration whose type is chosen by its `Role`.
  #
  # Create windows with `App#window`. Sizes are logical units unless a name says
  # pixels. Draw with either `#on_draw` (CPU) or `#on_render` (Vulkan, EGL).
  class Window
    # The states the compositor put a window in.
    @[Flags]
    enum States : UInt32
      Maximized
      Fullscreen
      Resizing
      Activated
      TiledLeft
      TiledRight
      TiledTop
      TiledBottom
      Suspended
      ConstrainedLeft
      ConstrainedRight
      ConstrainedTop
      ConstrainedBottom

      # :nodoc:
      # Decodes the array of xdg_toplevel.configure.
      def self.decode(bytes : Bytes) : self
        new(Window.flag_bits(bytes) & All.value)
      end

      # Returns whether the compositor sizes the window, so it fills its area
      # without rounded corners.
      def filled? : Bool
        maximized? || fullscreen?
      end

      # :nodoc:
      def free_sides : Sides
        return Sides::None if filled?
        sides = Sides::All
        sides &= ~Sides::Left if tiled_left?
        sides &= ~Sides::Right if tiled_right?
        sides &= ~Sides::Top if tiled_top?
        sides &= ~Sides::Bottom if tiled_bottom?
        sides
      end
    end

    # The window actions a compositor supports.
    @[Flags]
    enum Capabilities : UInt32
      # `Window#show_menu` opens a menu.
      WindowMenu
      Maximize
      Fullscreen
      Minimize

      # :nodoc:
      # Decodes the array of xdg_toplevel.wm_capabilities.
      def self.decode(bytes : Bytes) : self
        new(Window.flag_bits(bytes) & All.value)
      end
    end

    # :nodoc:
    # Turns a native-endian u32 array of values counted from 1 into flag bits.
    def self.flag_bits(bytes : Bytes) : UInt32
      bits = 0_u32
      (bytes.size // 4).times do |index|
        value = IO::ByteFormat::SystemEndian.decode(UInt32, bytes[index * 4, 4])
        bits |= 1_u32 << (value - 1) if 1 <= value <= 32
      end
      bits
    end

    # The frame a GPU renderer has to present.
    record RenderFrame,
      width : Int32,
      height : Int32,
      pixel_width : Int32,
      pixel_height : Int32,
      scale : Float64,
      corners : Corners,
      damage : Slice(Rect) do
      # Returns the areas that changed since the previous frame, in physical
      # pixels from the top left. They never overlap.
      #
      # A swapchain image can be older than the previous frame, so repaint only
      # these areas if the image holds that frame.
      def damage : Slice(Rect)
        @damage
      end
    end

    getter app : App
    getter role : Role::Any
    getter style : Style
    getter width : Int32
    getter height : Int32
    getter states = States::None
    # Returns the actions the compositor supports for this window, so a title bar
    # can leave out buttons that would do nothing. Always empty unless the window
    # is a toplevel or a dialog.
    getter capabilities = Capabilities::None
    # Returns the outputs the window is on, in the order it entered them. Empty
    # while the window isn't shown.
    getter outputs = [] of Output
    getter? closed = false

    # Returns whether the compositor draws a title bar and border. The window
    # then has square corners and no shadow of its own.
    getter? decorated = false
    @parent : Window?

    # Returns the cursor shown over the window, or nil when it is hidden.
    getter cursor : Cursor | CursorImage | Nil = Cursor::Default

    # Returns the underlying surface. The window keeps ownership.
    getter surface : Wayland::Protocol::WlSurface

    # Returns the largest size the compositor suggests for the window, as width and
    # height, or nil if it gave none.
    getter bounds : {Int32, Int32}?

    @on_draw : (Canvas ->)?
    @on_render : (RenderFrame ->)?
    @on_redraw : (->)?
    # Whether `@on_redraw` was told about a frame that `#present` still owes.
    @awaiting = false
    @on_event : (Event::Any ->)?
    @on_close : (-> Bool)?
    @viewport : Wayland::Protocol::WpViewport?
    @fractional : Wayland::Protocol::WpFractionalScaleV1?
    @frame : Wayland::Protocol::WlCallback?
    @ack : UInt32?
    @shell : Shell
    @buffers : ShmBufferPool
    @shadow : ShadowSurfaces?
    @blur : BackgroundBlur?

    # :nodoc:
    getter shell : Shell
    # :nodoc:
    getter children = [] of Window
    @placement : Placement?
    # A popup size asked for before the first configure.
    @requested : {Int32, Int32}?
    # Token to activate the window with once it is configured.
    @activation_token : String?

    # :nodoc:
    def initialize(@app : App, @role : Role::Any, size : {Int32, Int32}, @style : Style)
      @width, @height = size
      raise ArgumentError.new("window size must be positive") if @width < 1 || @height < 1
      @floating = size
      @density = PixelScale.new
      @position = {0, 0}
      @configured = false
      @recommit = false
      @dirty = true
      @urgent = false
      @repaint = true
      @damage = Region.new

      link = ShellLink.new
      @surface = @app.compositor.create_surface(@app.handle) do |_, _, event|
        case event
        when Wayland::Protocol::WlSurface::Event::PreferredBufferScale
          link.window.prefer_buffer_scale(event.factor)
        when Wayland::Protocol::WlSurface::Event::Enter
          link.window.enter_output(event.output)
        when Wayland::Protocol::WlSurface::Event::Leave
          link.window.leave_output(event.output)
        end
      end
      # A fractional buffer needs a viewport to map it back to the logical size.
      if (viewporter = @app.viewporter) && (scales = @app.fractional_scales)
        @viewport = viewporter.get_viewport(@surface, Wayland::NoopData.new)
        @fractional = scales.get_fractional_scale(@surface, @app.handle) do |_, _, event|
          if event.is_a?(Wayland::Protocol::WpFractionalScaleV1::Event::PreferredScale)
            link.window.rescale(event.scale)
          end
        end
      end
      @shell = Shell.build(@app, @surface, @role, size, link)
      @buffers = ShmBufferPool.new(@app.shm, @app.handle)
      link.window = self
      @role.parent.try(&.children.push(self))
      case role = @role
      when Role::Dialog   then @parent = role.parent
      when Role::Toplevel then @parent = role.above
      end
      if role = @role.as?(Role::Subsurface)
        @position = {role.x, role.y}
        role.parent.recommit
      end
      @configured = @shell.configured?
      # Older compositors never list the actions, so assume all of them.
      @capabilities = Capabilities::All if @shell.is_a?(ToplevelShell)
      # The first commit carries no buffer; it asks for the initial configure.
      @surface.commit if !@configured && @shell.initial_commit?
    end

    # Sets the block that draws the content with the CPU. The canvas already
    # holds the background of the style, and corners are rounded afterwards.
    def on_draw(&block : Canvas ->) : Nil
      @on_render = nil
      @on_redraw = nil
      @awaiting = false
      @on_draw = block
      redraw
    end

    # Sets the block that draws the content with a GPU renderer.
    #
    # The block must present to a swapchain or EGL surface made from
    # `App#display_ptr` and `#surface_ptr`, sized to the pixel size of the frame,
    # before it returns. The renderer paints the background itself, premultiplied
    # and cut to the corners of the frame.
    #
    # Use swap interval 0, or mailbox mode in Vulkan: `App` already paces frames,
    # and a blocking swap stalls every window.
    # Release GPU objects of the surface before `#close`, for example in `#on_close`.
    def on_render(&block : RenderFrame ->) : Nil
      @on_draw = nil
      @on_redraw = nil
      @awaiting = false
      @on_render = block
      redraw
    end

    # Sets the block that is told when the window needs a new frame, for programs
    # that draw at a time of their own choosing. They show the frame with
    # `#present`, from the block or later.
    #
    # The block is called once per frame needed. A new size takes effect with the
    # next `#present`.
    def on_redraw(&block : ->) : Nil
      @on_draw = nil
      @on_render = nil
      @awaiting = false
      @on_redraw = block
      redraw
    end

    # Shows a frame now. The block presents it, under the rules of `#on_render`.
    #
    # Returns false without calling the block if the window can't show anything:
    # before the compositor configured it, while it is hidden or once it is closed.
    # `Event::FrameShown` tells when the next frame is due.
    #
    # ```
    # window.present do |frame|
    #   renderer.draw(frame.pixel_width, frame.pixel_height)
    #   egl.swap_buffers
    # end
    # ```
    def present(&block : RenderFrame ->) : Bool
      return false if closed? || @hidden || !@configured
      begin
        render_frame(block)
      rescue error
        owe_frame
        raise error
      end
      @app.wake
      true
    end

    # Shows *buffer* now, such as one made from a dma-buf. It is stretched to the
    # window where the compositor supports that, and must have the pixel size of
    # the window elsewhere.
    #
    # Returns false without using *buffer* if the window can't show anything.
    # The caller owns *buffer* and must leave its memory alone until the
    # compositor sends its `Wayland::Protocol::WlBuffer::Event::Release`.
    def present(buffer : Wayland::Protocol::WlBuffer) : Bool
      present do |_|
        @surface.attach(buffer, 0, 0)
        @surface.damage_buffer(0, 0, Int32::MAX, Int32::MAX)
      end
    end

    # Sets the block that receives window events.
    def on_event(&block : Event::Any ->) : Nil
      @on_event = block
    end

    # Sets the block that decides whether a close request closes the window.
    # Without one, every request does. For popups and layers it runs after
    # `Event::Dismissed`; one that is kept open may no longer be visible, and
    # stays allocated until `#close`.
    def on_close(&block : -> Bool) : Nil
      @on_close = block
    end

    # Requests a new frame. Calls between two frames are merged.
    def redraw : Nil
      @dirty = @repaint = true
      @app.wake
    end

    # Requests a new frame in which only a rectangle in logical units changed.
    #
    # The next frame repaints all requested rectangles, or the whole window if
    # `#redraw` was called too or its size, scale or state changed.
    #
    # ```
    # window.redraw(20, 40, 2, 18) # a blinking text cursor
    # ```
    def redraw(x : Number, y : Number, width : Number, height : Number) : Nil
      right = pixel_width
      bottom = pixel_height
      rect = Rect.between(
        (x * scale).floor.clamp(0, right).to_i,
        (y * scale).floor.clamp(0, bottom).to_i,
        ((x + width) * scale).ceil.clamp(0, right).to_i,
        ((y + height) * scale).ceil.clamp(0, bottom).to_i)
      return if rect.empty?
      @damage.add(rect) unless @repaint
      @dirty = true
      @app.wake
    end

    def style=(@style : Style) : Style
      redraw
      @style
    end

    # Returns the number of physical pixels per logical unit.
    def scale : Float64
      @density.factor
    end

    def pixel_width : Int32
      @density.pixels(@width)
    end

    def pixel_height : Int32
      @density.pixels(@height)
    end

    # Returns the raw `wl_surface*` for Vulkan or EGL, null once closed.
    def surface_ptr : Void*
      closed? ? Pointer(Void).null : @surface.id.as_ptr.as(Void*)
    end

    # Changes the title. Roles without a title ignore it.
    def title=(title : String) : String
      request(&.title=(title))
      title
    end

    # Changes the application id, which names the desktop file of the window.
    # Only toplevels and dialogs have one.
    def app_id=(app_id : String) : String
      request(&.app_id=(app_id))
      app_id
    end

    # Returns the open window that this toplevel or dialog stays above, if any.
    def parent : Window?
      @parent.try { |parent| parent unless parent.closed? }
    end

    # Keeps this toplevel or dialog above *parent*, or above nothing when nil.
    # A popup or subsurface stands for the window it belongs to. Closing
    # *parent* does not close this window, unlike the parent of a
    # `Role::Dialog`. Other roles ignore it.
    #
    # Raises `InvalidParent` when *parent* is closed, belongs to another app,
    # is not a toplevel or dialog, or already stays above this window.
    def parent=(parent : Window?) : Window?
      return parent if closed? || !@shell.is_a?(ToplevelShell)
      above = parent.try { |window| stacking_parent(window) }
      @parent = above
      request(&.parent=(above.try(&.shell.xdg_toplevel)))
      parent
    end

    private def stacking_parent(window : Window) : Window
      while (role = window.role).is_a?(Role::Popup | Role::Subsurface)
        window = role.parent
      end
      raise InvalidParent.new("parent window is closed") if window.closed?
      raise InvalidParent.new("parent window belongs to another app") unless window.app.same?(@app)
      raise InvalidParent.new("parent window is not a toplevel or dialog") unless window.shell.is_a?(ToplevelShell)
      ancestor = window
      while ancestor
        raise InvalidParent.new("parent window already stays above this one") if ancestor.same?(self)
        ancestor = ancestor.parent
      end
      window
    end

    # Asks the compositor to block input to the parent while this toplevel or
    # dialog is open. Compositors without dialog support ignore it.
    def modal=(value : Bool) : Bool
      request(&.modal=(value))
      value
    end

    # Asks the compositor to draw a title bar and border around a toplevel or
    # dialog, or to stop doing so. The compositor decides: `#decorated?` tells
    # the outcome and `Event::DecorationChanged` reports it.
    def decorated=(value : Bool) : Bool
      request(&.decorated=(value))
      value
    end

    # Returns the icon set with `#icon=`.
    getter icon : Icon?

    # Changes the icon shown in task bars and window lists, nil for the one of
    # the application.
    #
    # Roles without an icon and compositors without the protocol ignore it.
    def icon=(icon : Icon?) : Icon?
      apply_icon(icon)
      @icon = icon
    end

    # :nodoc:
    def apply_icon(icon : Icon?) : Nil
      return if closed?
      return unless icons = @app.icons
      return unless toplevel = @shell.xdg_toplevel
      icons.assign(toplevel, icon)
      recommit
    end

    # Asks the compositor to maximize or restore the window.
    def maximized=(value : Bool) : Bool
      request(&.maximized=(value))
      value
    end

    # Asks the compositor to enter or leave fullscreen.
    def fullscreen=(value : Bool) : Bool
      request(&.fullscreen=(value))
      value
    end

    # Asks the compositor to show the window fullscreen on *output*.
    #
    # Raises `Wayland::Error` if *output* is disconnected.
    def fullscreen=(output : Output) : Output
      screen = output.proxy || raise Wayland::Error.new("output is disconnected")
      request(&.fullscreen=(screen))
      output
    end

    # Asks the compositor to minimize the window.
    def minimize : Nil
      request(&.minimize)
    end

    # Asks for a new content size. A filled or tiled window takes it once it is
    # restored, and the compositor may adjust the size of a popup or layer.
    # Lock screens always cover their output.
    def resize(width : Int32, height : Int32) : Nil
      raise ArgumentError.new("window size must be positive") if width < 1 || height < 1
      return if closed? || @role.is_a?(Role::LockScreen)
      @floating = {width, height}
      return reposition if @role.is_a?(Role::Popup)
      return recommit if @shell.request_size(width, height)
      apply_size(width, height) if @configured && !@states.filled? && !tiled?(@states)
    end

    # Moves a subsurface to a position relative to its parent. Other windows
    # ignore it.
    def move(x : Int32, y : Int32) : Nil
      return if closed? || !@shell.move(x, y)
      @position = {x, y}
      @role.parent.try(&.recommit)
    end

    # Returns whether a subsurface shows its frames together with the parent's.
    # False for other windows.
    def sync? : Bool
      role = @role
      role.is_a?(Role::Subsurface) && role.sync?
    end

    # Sets whether a subsurface shows its frames together with the parent's or
    # as soon as they are drawn. Other windows ignore it.
    def sync=(value : Bool) : Bool
      role = @role
      if !closed? && role.is_a?(Role::Subsurface) && role.sync? != value
        @role = Role::Subsurface.new(role.parent, role.x, role.y, sync: value)
        @shell.sync = value
        role.parent.recommit
      end
      value
    end

    # Shows a subsurface directly above *other*, which is its parent or another
    # subsurface of the same parent.
    #
    # Returns whether it was restacked: false for other windows and roles.
    def place_above(other : Window) : Bool
      stack(other, above: true)
    end

    # Shows a subsurface directly below *other*, which is its parent or another
    # subsurface of the same parent.
    #
    # Returns whether it was restacked: false for other windows and roles.
    def place_below(other : Window) : Bool
      stack(other, above: false)
    end

    # Changes the given settings of a layer window and keeps the others.
    #
    # Returns false, and changes nothing, for other roles and when the
    # compositor cannot change the *level* of an open window.
    #
    # ```
    # window.adjust_layer(margins: {0, 0, 8, 0}, exclusive: 40)
    # ```
    def adjust_layer(*, level : Role::Layer::Level? = nil, anchors : Sides? = nil,
                     margins : {Int32, Int32, Int32, Int32}? = nil, exclusive : Int32? = nil,
                     keyboard : Role::Layer::Keyboard? = nil) : Bool
      return false if closed?
      return false unless (role = @role).is_a?(Role::Layer)
      adjusted = role.adjust(level, anchors, margins, exclusive, keyboard)
      return false unless @shell.adjust(adjusted)
      @role = adjusted
      # Sides that meet the screen edge lose their shadow and round corners.
      redraw if adjusted.free_sides != role.free_sides
      recommit
      true
    end

    # Returns whether the window was hidden with `#hide`.
    getter? hidden = false

    # Takes a layer or subsurface off the screen until `#show`, and dismisses
    # its popups. The window keeps its settings and frees reserved space.
    #
    # Returns false for other roles and when already hidden.
    def hide : Bool
      return false if closed? || @hidden
      return false unless @role.is_a?(Role::Layer | Role::Subsurface)
      @hidden = true
      dismiss_popups
      # A handler may have closed the window or shown it again.
      return true if closed? || !@hidden
      @unmapped = true
      @configured = false
      @ack = nil
      cancel_frame
      @surface.attach(nil, 0, 0)
      commit
      @app.wake
      true
    end

    # Shows a window hidden with `#hide` again. Returns false if it was not.
    def show : Bool
      return false if closed? || !@hidden
      @hidden = false
      return true unless @unmapped
      @unmapped = false
      case role = @role
      when Role::Layer
        # A new role object cannot receive configures sent before the window
        # was hidden, which must not be acknowledged any more.
        @shell.destroy
        link = ShellLink.new
        link.window = self
        @shell = Shell.build(@app, @surface, role, @floating, link)
        @surface.commit
      else
        @configured = true
        @dirty = @urgent = @repaint = true
      end
      @app.wake
      true
    end

    # Moves a popup to *placement*. Other windows ignore it, and so do
    # compositors that cannot move an open popup.
    def placement=(placement : Placement) : Placement
      @placement = placement
      reposition if @role.is_a?(Role::Popup) && !closed?
      placement
    end

    # Sets the smallest size the user can give the window; nil removes the limit.
    def min_size=(size : {Int32, Int32}?) : {Int32, Int32}?
      request { |shell| shell.min_size = size }
      recommit
      size
    end

    # Sets the largest size the user can give the window; nil removes the limit.
    def max_size=(size : {Int32, Int32}?) : {Int32, Int32}?
      request { |shell| shell.max_size = size }
      recommit
      size
    end

    private def reposition : Nil
      return unless (role = @role).is_a?(Role::Popup)
      return @requested = @floating unless @configured
      placed = @shell.place(@placement || role.placement, @floating)
      apply_size(*@floating) unless placed
      @app.wake
    end

    private def apply_size(width : Int32, height : Int32) : Nil
      return if width == @width && height == @height
      @width = width
      @height = height
      @dirty = @urgent = @repaint = true
      @app.wake
      emit(Event::Resized.new(width, height))
    end

    # Sets the cursor shown over the window; nil hides it. A `Cursor` shape comes
    # from the user's cursor theme.
    def cursor=(cursor : Cursor | CursorImage | Nil) : Cursor | CursorImage | Nil
      return cursor if cursor == @cursor
      @cursor = cursor
      @app.seats.each(&.refresh_cursor(self)) unless closed?
      @app.wake
      cursor
    end

    # Returns how the window asks to hold the pointer.
    getter pointer_mode = PointerMode::Free

    # Asks to hold the pointer whenever it is over the window, until set back to
    # `PointerMode::Free`. `Event::PointerModeChanged` tells when this is in force.
    #
    # Raises `MissingProtocol` if the compositor cannot hold the pointer.
    def pointer_mode=(mode : PointerMode) : PointerMode
      return mode if mode == @pointer_mode
      unless mode.free? || @app.pointer_constraints
        raise MissingProtocol.new("zwp_pointer_constraints_v1")
      end
      @pointer_mode = mode
      @app.seats.each(&.constrain(self)) unless closed?
      @app.wake
      mode
    end

    # Tells the compositor where to put the pointer once a lock ends. Returns
    # false unless `#pointer_mode` is `PointerMode::Locked` and a pointer exists.
    #
    # Call it before leaving the locked mode, and not from a render handler.
    def hint_pointer(x : Float64, y : Float64) : Bool
      return false if closed? || @app.seats.count(&.hint_pointer(self, x, y)).zero?
      @surface.commit if configured?
      @app.wake
      true
    end

    # Text field that has the focus in this window, or nil.
    getter text_input : TextInput? = nil

    # Tells the input method which text field has the focus, or nil for none.
    #
    # Set it again when the text or its cursor changes. When the focus moves to
    # another field, set nil in between so that unfinished text is dropped.
    # The input method answers with `Event::PreeditChanged`,
    # `Event::TextDeleted` and `Event::TextCommitted`.
    # Raises `MissingProtocol` if the compositor supports no input methods.
    def text_input=(input : TextInput?) : TextInput?
      return input if input == @text_input
      raise MissingProtocol.new("zwp_text_input_manager_v3") if input && @app.text_inputs.nil?
      @text_input = input
      @app.seats.each(&.update_text_input(self)) unless closed?
      @app.wake
      input
    end

    # Lets the user drag the window. Returns false unless a mouse button or
    # touch point is held on the window.
    #
    # ```
    # window.on_event do |event|
    #   window.begin_move if event.is_a?(WindowUtil::Window::Event::ButtonPressed)
    # end
    # ```
    #
    # The compositor takes over the pointer, so the button release may never be
    # reported.
    def begin_move : Bool
      with_press(held: true) { |seat, serial| @shell.begin_move(seat.proxy, serial) }
    end

    # Lets the user resize the window by *edge*. Returns false in the same cases
    # as `#begin_move`.
    def begin_resize(edge : ResizeEdge) : Bool
      with_press(held: true) { |seat, serial| @shell.begin_resize(seat.proxy, serial, edge) }
    end

    # Shows the compositor's window menu at a position in the window. Returns
    # false when nothing was pressed on the window yet.
    def show_menu(x : Number, y : Number) : Bool
      with_press(held: false) { |seat, serial| @shell.show_menu(seat.proxy, serial, x.to_i, y.to_i) }
    end

    # Requests a token that lets another program take the focus, and calls the
    # block with it once.
    #
    # Pass the token to a program you start as `XDG_ACTIVATION_TOKEN` in its
    # environment. The token is nil when the compositor offers none, so start the
    # program either way. The block still runs if this window closes meanwhile.
    # *app_id* names the program to activate, if known.
    #
    # Request it while handling a click or key press: the compositor may ignore
    # tokens that do not come from user input.
    #
    # ```
    # window.activation_token("org.kde.dolphin") do |token|
    #   Process.new("dolphin", env: {"XDG_ACTIVATION_TOKEN" => token})
    # end
    # ```
    def activation_token(app_id : String? = nil, &block : String? ->) : Nil
      if activation = @app.activation
        activation.request(closed? ? nil : @surface, @app.latest_serial, app_id, &block)
      else
        block.call(nil)
      end
    end

    # Asks for the focus with a *token* from another program and returns whether
    # it could ask. The compositor decides, and may only highlight the window.
    #
    # `App` does this by itself with the token its process was started with.
    def activate(token : String) : Bool
      return false if closed? || token.empty?
      return false unless activation = @app.activation
      if @configured
        activation.activate(token, @surface)
      else
        # The compositor may not know the window before its first configure.
        @activation_token = token
      end
      true
    end

    # Asks the user to look at this window, such as with a highlighted taskbar
    # entry, and returns whether it could ask. The compositor decides how, and
    # may give the window the focus instead.
    def request_attention : Bool
      return false if closed?
      return false unless activation = @app.activation
      activation.request(nil, nil, nil) { |token| activate(token) if token }
      true
    end

    # Starts dragging *payload* from this window and returns whether it could.
    #
    # Call it while a button, finger or pen pressed on this window is still
    # down, usually after it moved a little. The drag then takes over the
    # pointer, so the release is not reported. *actions* are what the target
    # may do; `Event::DragFinished` tells what it did.
    def begin_drag(payload : Payload, actions : DragActions = DragActions::Copy) : Bool
      return false if payload.empty? || actions.none?
      with_press(held: true) { |seat, serial| seat.start_drag(self, payload, actions, serial, nil) }
    end

    # Starts dragging *payload* with a picture of *width* by *height* under the pointer.
    #
    # The block draws the picture once, on a transparent canvas:
    #
    # ```
    # window.begin_drag(payload, width: 120, height: 32) do |canvas|
    #   canvas.clear(color)
    # end
    # ```
    def begin_drag(payload : Payload, actions : DragActions = DragActions::Copy, *,
                   width : Int32, height : Int32, & : Canvas ->) : Bool
      return false if payload.empty? || actions.none?
      with_press(held: true) do |seat, serial|
        next false unless seat.clipboard.supported?
        icon = Picture.new(@app, width, height, scale) { |canvas| yield canvas }
        seat.start_drag(self, payload, actions, serial, icon)
      end
    end

    # Destroys the window without asking `#on_close`. Does nothing when closed.
    def close : Nil
      return if closed?
      @closed = true
      @role.parent.try(&.children.delete(self))
      # The protocol forbids destroying a popup below another one.
      while child = @children.last?
        child.close
      end
      cancel_frame
      @fractional.try(&.destroy)
      @viewport.try(&.destroy)
      @blur.try(&.destroy)
      @shadow.try(&.destroy)
      @app.seats.each(&.constrain(self))
      @app.seats.each(&.update_text_input(self))
      @shell.destroy
      @surface.destroy
      @buffers.destroy
      @app.forget(self)
    end

    # :nodoc:
    def request_close : Nil
      return if closed?
      close if @on_close.try(&.call) != false
    end

    # :nodoc:
    def configure(configure : ShellConfigure) : Nil
      return if closed? || @hidden
      @ack = configure.serial
      first = !@configured
      @configured = true
      if token = @activation_token
        @activation_token = nil
        activate(token)
      end

      states = configure.states
      restated = states != @states
      @states = states
      recapable = configure.capabilities != @capabilities
      @capabilities = configure.capabilities
      redecorated = configure.decorated != @decorated
      @decorated = configure.decorated
      if position = configure.position
        @position = position
      end
      width, height = @floating
      @bounds = configure.bounds
      if bounds = @bounds
        width = {width, bounds[0]}.min
        height = {height, bounds[1]}.min
      end
      width = configure.width if configure.width > 0
      height = configure.height if configure.height > 0
      resized = width != @width || height != @height
      @width = width
      @height = height
      @floating = {width, height} unless states.filled? || tiled?(states)

      @dirty = @urgent = @repaint = true if first || resized || restated || recapable || redecorated
      emit(Event::StatesChanged.new(states)) if restated
      emit(Event::CapabilitiesChanged.new(capabilities)) if recapable
      emit(Event::DecorationChanged.new(decorated?)) if redecorated
      emit(Event::Resized.new(width, height)) if resized
      return if closed?
      if requested = @requested
        @requested = nil
        @floating = requested
        reposition
      end
    end

    # :nodoc:
    # Returns the window's nearest ancestor that is not a subsurface, itself
    # included, and the window's position in it.
    def host : {Window, Int32, Int32}
      window, x, y = self, 0, 0
      while (role = window.role).is_a?(Role::Subsurface)
        x += window.position[0]
        y += window.position[1]
        window = role.parent
      end
      {window, x, y}
    end

    # Returns where a popup or subsurface is relative to its parent, in logical
    # units. The compositor places popups, so theirs is known once they are
    # `#configured?`. Other windows return `{0, 0}`.
    getter position : {Int32, Int32}

    # :nodoc:
    # Commits the surface even if there is nothing to draw, for state that
    # applies with a commit, such as the position of a subsurface.
    def recommit : Nil
      return if closed?
      @recommit = true
      @app.wake
    end

    # Returns whether the compositor gave the window its size and state, which it
    # needs before it can show a frame or be the parent of a popup.
    def configured? : Bool
      @configured
    end

    # :nodoc:
    # Closes a popup and everything opened from it on the user's behalf, unless
    # the `#on_close` block objects.
    def dismiss : Nil
      return if closed?
      @children.reverse.each(&.dismiss)
      emit(Event::Dismissed.new)
      close if @on_close.try(&.call) != false
    end

    # :nodoc:
    # Dismisses the popups opened from the window or from its subsurfaces.
    def dismiss_popups : Nil
      @children.reverse.each do |child|
        case child.role
        when Role::Popup      then child.dismiss
        when Role::Subsurface then child.dismiss_popups
        end
      end
    end

    # :nodoc:
    # Returns whether commits wait for the parent, because the window or a
    # subsurface it is embedded in is synchronized.
    def synced? : Bool
      window = self
      while (role = window.role).is_a?(Role::Subsurface)
        return true if role.sync?
        window = role.parent
      end
      false
    end

    # :nodoc:
    def enter_output(proxy : Wayland::Protocol::WlOutput) : Nil
      output = @app.output_for(proxy)
      return if output.nil? || @outputs.includes?(output)
      @outputs << output
      emit(Event::OutputsChanged.new)
    end

    # :nodoc:
    def leave_output(proxy : Wayland::Protocol::WlOutput) : Nil
      @app.output_for(proxy).try { |output| drop_output(output) }
    end

    # :nodoc:
    def drop_output(output : Output) : Nil
      emit(Event::OutputsChanged.new) if @outputs.delete(output)
    end

    # :nodoc:
    def prefer_buffer_scale(factor : Int32) : Nil
      rescale(PixelScale.whole(factor).units) if factor > 0 && @fractional.nil?
    end

    # :nodoc:
    def rescale(units : UInt32) : Nil
      return if closed? || units == 0 || units == @density.units
      @density = PixelScale.new(units)
      @dirty = @urgent = @repaint = true
      @app.seats.each(&.refresh_cursor(self)) if @cursor.is_a?(CursorImage) || @app.cursor_shapes.nil?
      emit(Event::ScaleChanged.new(scale))
    end

    # :nodoc:
    # Brings the surface up to date. The app calls this once per loop turn.
    def update : Nil
      return if closed? || !@configured
      # Synchronized frames apply with this window's commit, so they go first.
      @children.reverse.each { |child| child.update if child.synced? } unless @children.empty?
      return if closed? || !@configured
      if @dirty && (@urgent || @frame.nil?)
        paint
      elsif @awaiting
        # The ack waits for the frame it belongs to.
        if @recommit
          @recommit = false
          commit
        end
      elsif @ack || @recommit
        stage_ack
        commit
      end
    end

    private def commit : Nil
      @surface.commit
      @role.parent.try(&.recommit) if synced?
    end

    private def cancel_frame : Nil
      @frame.try { |callback| @app.connection.backend.destroy_object(callback.id) }
      @frame = nil
    end

    private def stack(other : Window, above : Bool) : Bool
      return false if closed? || other.closed? || other.same?(self)
      return false unless (role = @role).is_a?(Role::Subsurface)
      unless other.same?(role.parent)
        sibling = other.role
        return false unless sibling.is_a?(Role::Subsurface) && sibling.parent.same?(role.parent)
      end
      return false unless @shell.stack(other.surface, above)
      role.parent.recommit
      true
    end

    private def paint : Nil
      if render = @on_render
        render_frame(render)
      elsif request = @on_redraw
        @dirty = @urgent = false
        @awaiting = true
        request.call
      else
        draw_frame
      end
    rescue error
      owe_frame
      raise error
    end

    # Asks for the frame again that an error cut short. It is urgent because the
    # frame callback may never have been committed, so waiting for it could stall
    # the window.
    private def owe_frame : Nil
      @dirty = @urgent = @repaint = true
    end

    private def draw_frame : Nil
      # Without a free buffer the frame stays dirty until one is released.
      return unless buffer = @buffers.acquire(pixel_width, pixel_height)
      begin_frame
      damage = @buffers.prepare(buffer, take_damage)
      canvas = Canvas.new(buffer.pixels, buffer.width, buffer.height, scale, damage.rects)
      canvas.clear(@style.background)
      @on_draw.try(&.call(canvas))
      return if closed?
      canvas.clip_corners(shape.corners)
      @surface.attach(@buffers.submit(buffer, damage), 0, 0)
      damage.rects.each { |rect| @surface.damage_buffer(rect.x, rect.y, rect.width, rect.height) }
      commit
    end

    private def render_frame(render : RenderFrame ->) : Nil
      begin_frame
      damage = take_damage
      render.call(RenderFrame.new(@width, @height, pixel_width, pixel_height, scale, shape.corners, damage.rects))
      return if closed?
      # Presenting commits the staged state. This commit is empty then, and
      # delivers that state when the block did not present.
      commit
    end

    # Returns what the next frame repaints. Requests made from here on, such as
    # by the draw block, belong to the frame after it.
    private def take_damage : Region
      damage = @repaint ? Region.full(pixel_width, pixel_height) : @damage
      @damage = Region.new
      @repaint = false
      damage
    end

    # Stages everything that belongs to the next commit.
    private def begin_frame : Nil
      @dirty = @urgent = @awaiting = false
      stage_ack
      @shell.resize(@width, @height)
      if viewport = @viewport
        viewport.set_destination(@width, @height)
      else
        @surface.set_buffer_scale((@density.units // PixelScale::UNIT).to_i32)
      end
      stage_surroundings
      @frame = @surface.frame(@app.handle) do |_, callback, event|
        # An urgent frame replaces the callback; the older one no longer counts.
        if @frame.try(&.id) == callback.id
          @frame = nil
          emit(Event::FrameShown.new(event.callback_data))
        end
      end
    end

    # Stages shadow and blur. Their objects exist once a style asks for them.
    private def stage_surroundings : Nil
      shape = self.shape
      if shadows = @shadow ||= (create_shadow if @style.shadow)
        shadows.update(@style.shadow, shape, @density)
      end
      if blur = @blur ||= (create_blur if @style.blur? && @app.blur?)
        blur.update(@style.blur? && @app.blur? ? shape : nil)
      end
    end

    private def create_shadow : ShadowSurfaces?
      return unless subcompositor = @app.subcompositor
      return unless viewporter = @app.viewporter
      ShadowSurfaces.new(@app, subcompositor, viewporter, @surface)
    end

    private def create_blur : BackgroundBlur?
      BackgroundBlur.create(@app, @surface)
    end

    private def shape : Shape
      Shape.new(@width, @height, @style.radius, free_sides)
    end

    private def free_sides : Sides
      return Sides::None if decorated?
      case role = @role
      when Role::Layer      then role.free_sides
      when Role::LockScreen then Sides::None
      else                       @states.free_sides
      end
    end

    private def stage_ack : Nil
      @ack.try { |serial| @shell.ack(serial) }
      @ack = nil
      @recommit = false
    end

    private def tiled?(states : States) : Bool
      states.tiled_left? || states.tiled_right? || states.tiled_top? || states.tiled_bottom?
    end

    private def request(& : Shell ->) : Nil
      return if closed?
      yield @shell
      @app.wake
    end

    # Yields the seat and serial of the latest press on this window.
    private def with_press(held : Bool, & : Seat, UInt32 -> Bool) : Bool
      return false if closed?
      latest = nil
      @app.seats.each do |seat|
        next unless press = seat.press_on(self, held)
        latest = {seat, press} if latest.nil? || press.order > latest[1].order
      end
      return false unless latest
      done = yield latest[0], latest[1].serial
      @app.wake
      done
    end

    # :nodoc:
    def deliver(event : Event::Any) : Nil
      emit(event)
    end

    private def emit(event : Event::Any) : Nil
      @on_event.try(&.call(event)) unless closed?
    end
  end
end
