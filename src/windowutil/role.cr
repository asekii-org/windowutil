module WindowUtil
  class Window
    # What a window is to the compositor. Every role gives the same `Window`.
    module Role
      # :nodoc:
      # Returns the window that popups and subsurfaces above *window* lead to.
      def self.owner(window : Window) : Window
        while (role = window.role).is_a?(Popup | Subsurface)
          window = role.parent
        end
        window
      end

      # An ordinary application window.
      struct Toplevel
        getter title : String
        getter app_id : String?
        # Returns the smallest size the user can give the window.
        getter min_size : {Int32, Int32}?
        # Returns the largest size the user can give the window.
        getter max_size : {Int32, Int32}?

        # Returns the window this one opened above.
        getter above : Window?

        # Creates a toplevel role. The window stays above *above* from the start,
        # but does not close with it; `Window#parent=` changes this later. When
        # *above* is a popup, the window that popup was opened from is used.
        def initialize(@title : String = "", @app_id : String? = nil, *,
                       @min_size : {Int32, Int32}? = nil, @max_size : {Int32, Int32}? = nil,
                       above : Window? = nil)
          @above = above.try { |window| Role.owner(window) }
        end

        def parent : Window?
          nil
        end
      end

      # A window that stays above its parent and closes with it.
      struct Dialog
        # Returns the toplevel or dialog window this dialog belongs to.
        getter parent : Window
        getter title : String
        getter app_id : String?
        # Returns whether the dialog asks to block input to its parent.
        getter? modal : Bool
        # Returns the smallest size the user can give the window.
        getter min_size : {Int32, Int32}?
        # Returns the largest size the user can give the window.
        getter max_size : {Int32, Int32}?

        # Creates a dialog role. When *parent* is a popup, the dialog belongs to
        # the window that popup was opened from.
        #
        # Compositors without dialog support ignore *modal*.
        def initialize(parent : Window, @title : String = "", @app_id : String? = nil, *, @modal : Bool = true,
                       @min_size : {Int32, Int32}? = nil, @max_size : {Int32, Int32}? = nil)
          @parent = Role.owner(parent)
        end
      end

      # A short-lived window placed next to a rectangle in its parent.
      struct Popup
        # Returns the window the popup is placed on.
        getter parent : Window
        getter placement : Placement
        # Returns whether the popup takes the keyboard and closes when the user
        # presses outside it.
        getter? grab : Bool
        # Returns whether pointer and touch input goes to what lies below.
        getter? passive : Bool

        def initialize(@parent : Window, @placement : Placement, *, @grab : Bool = false, @passive : Bool = false)
        end

        # Returns the role of a menu. Opening it closes every other open menu
        # except those it was opened from.
        def self.menu(parent : Window, placement : Placement) : self
          new(parent, placement, grab: true)
        end

        # Returns the role of a tooltip, which never receives input.
        def self.tooltip(parent : Window, placement : Placement) : self
          new(parent, placement, passive: true)
        end
      end

      # A panel, dock, wallpaper, notification or overlay, placed by the
      # compositor on the edges of an output.
      #
      # Anchoring to two opposite sides stretches the window between them, and
      # its size on that axis is ignored. Without anchors it is centered.
      #
      # ```
      # sides = WindowUtil::Window::Sides
      # panel = WindowUtil::Window::Role::Layer.new(
      #   anchors: sides::Top | sides::Left | sides::Right, exclusive: 32)
      # app.window(panel, size: {1, 32})
      # ```
      struct Layer
        alias Level = Wayland::Protocol::ZwlrLayerShellV1::Layer
        alias Keyboard = Wayland::Protocol::ZwlrLayerSurfaceV1::KeyboardInteractivity

        getter level : Level
        getter anchors : Sides
        # Returns the distance from each anchored side, as left, right, top and
        # bottom.
        getter margins : {Int32, Int32, Int32, Int32}
        # Returns the space other windows keep free, 0 for none, or -1 to
        # extend below the space other panels reserve.
        getter exclusive : Int32
        getter keyboard : Keyboard
        getter namespace : String
        # Returns the output to appear on, or `nil` if the compositor chooses.
        getter output : Output?

        def initialize(@level = Level::Top, *, @anchors = Sides::None,
                       @margins = {0, 0, 0, 0}, @exclusive = 0,
                       @keyboard = Keyboard::None, @namespace = "", @output = nil)
        end

        def parent : Window?
          nil
        end

        # :nodoc:
        def adjust(level : Level?, anchors : Sides?, margins : {Int32, Int32, Int32, Int32}?,
                   exclusive : Int32?, keyboard : Keyboard?) : Layer
          Layer.new(level || @level, anchors: anchors || @anchors, margins: margins || @margins,
            exclusive: exclusive || @exclusive, keyboard: keyboard || @keyboard,
            namespace: @namespace, output: @output)
        end

        # :nodoc:
        def stretch_x? : Bool
          @anchors.left? && @anchors.right?
        end

        # :nodoc:
        def stretch_y? : Bool
          @anchors.top? && @anchors.bottom?
        end

        # :nodoc:
        # Sides away from the screen edge, which get shadow and round corners.
        def free_sides : Sides
          left, right, top, bottom = @margins
          free = Sides::All
          free &= ~Sides::Left if @anchors.left? && left == 0
          free &= ~Sides::Right if @anchors.right? && right == 0
          free &= ~Sides::Top if @anchors.top? && top == 0
          free &= ~Sides::Bottom if @anchors.bottom? && bottom == 0
          free
        end
      end

      # A window embedded in *parent*, at a position relative to it. It moves
      # with the parent and may extend past its edges. Keyboard focus normally
      # stays with the parent. Compositors may ignore its background blur.
      #
      # It draws on its own schedule. With *sync*, its frames appear together
      # with the parent's next frame instead, so both change at once.
      struct Subsurface
        getter parent : Window
        getter x : Int32
        getter y : Int32

        # Returns whether its frames appear together with the parent's.
        getter? sync : Bool

        def initialize(@parent, @x = 0, @y = 0, *, @sync = false)
        end
      end

      # :nodoc:
      # A window that covers one output while the session is locked.
      struct LockScreen
        getter lock : Lock
        getter output : Output

        def initialize(@lock, @output)
        end

        def parent : Window?
          nil
        end
      end

      alias Any = Toplevel | Dialog | Popup | Layer | Subsurface | LockScreen
    end
  end
end
