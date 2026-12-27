module WindowUtil
  class Window
    # :nodoc:
    # A configure sequence in the same shape for every role.
    # A zero width or height leaves the choice to the window.
    record ShellConfigure,
      serial : UInt32,
      width : Int32,
      height : Int32,
      bounds : {Int32, Int32}?,
      states : Window::States,
      capabilities : Window::Capabilities = Window::Capabilities::None,
      decorated : Bool = false,
      position : {Int32, Int32}? = nil

    # :nodoc:
    # Forwards shell events to a window. Proxies are created before the window
    # exists, but events only arrive once the loop dispatches.
    class ShellLink
      property! window : Window
    end

    # :nodoc:
    # The protocol objects that give a surface its role. Requests a role does not
    # know are ignored.
    abstract class Shell
      abstract def ack(serial : UInt32) : Nil
      abstract def resize(width : Int32, height : Int32) : Nil
      abstract def destroy : Nil

      def title=(title : String) : Nil
      end

      def app_id=(app_id : String) : Nil
      end

      def parent=(parent : Wayland::Protocol::XdgToplevel?) : Nil
      end

      def modal=(value : Bool) : Nil
      end

      def decorated=(value : Bool) : Nil
      end

      def maximized=(value : Bool) : Nil
      end

      def fullscreen=(target : Bool | Wayland::Protocol::WlOutput) : Nil
      end

      def minimize : Nil
      end

      # These return whether the role can do it at all.
      def begin_move(seat : Wayland::Protocol::WlSeat, serial : UInt32) : Bool
        false
      end

      def begin_resize(seat : Wayland::Protocol::WlSeat, serial : UInt32, edge : ResizeEdge) : Bool
        false
      end

      def show_menu(seat : Wayland::Protocol::WlSeat, serial : UInt32, x : Int32, y : Int32) : Bool
        false
      end

      def min_size=(size : {Int32, Int32}?) : Nil
      end

      def max_size=(size : {Int32, Int32}?) : Nil
      end

      # Moves and resizes a popup. Returns false when the size has to be applied
      # by the window itself.
      def place(placement : Placement, size : {Int32, Int32}) : Bool
        false
      end

      # The object popups and dialogs attach to, where the role has one.
      def xdg_surface : Wayland::Protocol::XdgSurface?
        nil
      end

      def xdg_toplevel : Wayland::Protocol::XdgToplevel?
        nil
      end

      # Whether the window can draw without waiting for a configure.
      def configured? : Bool
        false
      end

      # Whether an empty first commit asks for the initial configure.
      def initial_commit? : Bool
        true
      end

      # Asks for a size that applies with the next commit and is answered by a
      # configure. Returns false if the window applies sizes in another way.
      def request_size(width : Int32, height : Int32) : Bool
        false
      end

      # Applies changed layer settings with the next commit.
      def adjust(role : Role::Layer) : Bool
        false
      end

      # Restacks the window next to *other*, with the parent's next commit.
      def stack(other : Wayland::Protocol::WlSurface, above : Bool) : Bool
        false
      end

      # Moves the window within its parent, with the parent's next commit.
      def move(x : Int32, y : Int32) : Bool
        false
      end

      # Sets whether the window's frames wait for the parent's next commit.
      def sync=(value : Bool) : Nil
      end

      # Takes a popup that was created without an xdg parent.
      def adopt(popup : Wayland::Protocol::XdgPopup) : Nil
      end

      # Whether the popup holds an input grab, which its own menus then need too.
      def grabbed? : Bool
        false
      end

      def self.build(app : App, surface : Wayland::Protocol::WlSurface, role : Role::Any, size : {Int32, Int32}, link : ShellLink) : Shell
        case role
        in Role::Toplevel, Role::Dialog
          ToplevelShell.new(app, surface, role, link)
        in Role::Popup
          PopupShell.new(app, surface, role, size, link)
        in Role::Layer
          LayerShell.new(app, surface, role, size, link)
        in Role::Subsurface
          SubsurfaceShell.new(app, surface, role)
        in Role::LockScreen
          LockShell.new(surface, role, link)
        end
      end
    end

    # :nodoc:
    class ToplevelShell < Shell
      # xdg_toplevel events collected until xdg_surface.configure completes them.
      private class Pending
        property width = 0
        property height = 0
        property bounds : {Int32, Int32}?
        property states = Window::States::None
        property capabilities = Window::Capabilities::All
        property? decorated = false
      end

      @xdg_surface : Wayland::Protocol::XdgSurface
      @toplevel : Wayland::Protocol::XdgToplevel
      @decoration : Wayland::Protocol::ZxdgToplevelDecorationV1?
      @dialogs : Wayland::Protocol::XdgWmDialogV1?
      @dialog : Wayland::Protocol::XdgDialogV1?

      def initialize(app : App, surface : Wayland::Protocol::WlSurface, role : Role::Toplevel | Role::Dialog, link : ShellLink)
        pending = Pending.new
        @xdg_surface = app.wm_base.get_xdg_surface(surface, app.handle) do |_, _, event|
          if event.is_a?(Wayland::Protocol::XdgSurface::Event::Configure)
            link.window.configure(ShellConfigure.new(event.serial, pending.width, pending.height, pending.bounds, pending.states, pending.capabilities, pending.decorated?))
          end
        end
        @toplevel = @xdg_surface.get_toplevel(app.handle) do |_, _, event|
          case event
          when Wayland::Protocol::XdgToplevel::Event::Configure
            pending.width = event.width
            pending.height = event.height
            pending.states = Window::States.decode(event.states)
          when Wayland::Protocol::XdgToplevel::Event::ConfigureBounds
            known = event.width > 0 && event.height > 0
            pending.bounds = known ? {event.width, event.height} : nil
          when Wayland::Protocol::XdgToplevel::Event::WmCapabilities
            pending.capabilities = Window::Capabilities.decode(event.capabilities)
          when Wayland::Protocol::XdgToplevel::Event::Close
            link.window.request_close
          end
        end

        @toplevel.set_title(role.title)
        role.app_id.try { |app_id| @toplevel.set_app_id(app_id) }
        role.min_size.try { |size| @toplevel.set_min_size(*size) }
        role.max_size.try { |size| @toplevel.set_max_size(*size) }
        @decoration = app.decorations.try do |manager|
          decoration = manager.get_toplevel_decoration(@toplevel, app.handle) do |_, _, event|
            if event.is_a?(Wayland::Protocol::ZxdgToplevelDecorationV1::Event::Configure)
              pending.decorated = event.mode.value == Wayland::Protocol::ZxdgToplevelDecorationV1::Mode::ServerSide
            end
          end
          decoration.set_mode(Wayland::Protocol::ZxdgToplevelDecorationV1::Mode::ClientSide)
          decoration
        end
        @dialogs = app.dialogs
        case role
        in Role::Toplevel
          role.above.try { |window| self.parent = window.shell.xdg_toplevel }
        in Role::Dialog
          self.parent = role.parent.shell.xdg_toplevel
          self.modal = true if role.modal?
        end
      end

      def app_id=(app_id : String) : Nil
        @toplevel.set_app_id(app_id)
      end

      def parent=(parent : Wayland::Protocol::XdgToplevel?) : Nil
        @toplevel.set_parent(parent)
      end

      def modal=(value : Bool) : Nil
        if value
          dialog = @dialog ||= @dialogs.try(&.get_xdg_dialog(@toplevel, Wayland::NoopData.new))
          dialog.try(&.set_modal)
        else
          @dialog.try(&.unset_modal)
        end
      end

      def decorated=(value : Bool) : Nil
        mode = value ? Wayland::Protocol::ZxdgToplevelDecorationV1::Mode::ServerSide : Wayland::Protocol::ZxdgToplevelDecorationV1::Mode::ClientSide
        @decoration.try(&.set_mode(mode))
      end

      def xdg_surface : Wayland::Protocol::XdgSurface?
        @xdg_surface
      end

      def xdg_toplevel : Wayland::Protocol::XdgToplevel?
        @toplevel
      end

      def min_size=(size : {Int32, Int32}?) : Nil
        @toplevel.set_min_size(*(size || {0, 0}))
      end

      def max_size=(size : {Int32, Int32}?) : Nil
        @toplevel.set_max_size(*(size || {0, 0}))
      end

      def ack(serial : UInt32) : Nil
        @xdg_surface.ack_configure(serial)
      end

      def resize(width : Int32, height : Int32) : Nil
        @xdg_surface.set_window_geometry(0, 0, width, height)
      end

      def title=(title : String) : Nil
        @toplevel.set_title(title)
      end

      def maximized=(value : Bool) : Nil
        value ? @toplevel.set_maximized : @toplevel.unset_maximized
      end

      def fullscreen=(target : Bool | Wayland::Protocol::WlOutput) : Nil
        case target
        in Wayland::Protocol::WlOutput then @toplevel.set_fullscreen(target)
        in true                        then @toplevel.set_fullscreen(nil)
        in false                       then @toplevel.unset_fullscreen
        end
      end

      def minimize : Nil
        @toplevel.set_minimized
      end

      def begin_move(seat : Wayland::Protocol::WlSeat, serial : UInt32) : Bool
        @toplevel.move(seat, serial)
        true
      end

      def begin_resize(seat : Wayland::Protocol::WlSeat, serial : UInt32, edge : ResizeEdge) : Bool
        @toplevel.resize(seat, serial, edge)
        true
      end

      def show_menu(seat : Wayland::Protocol::WlSeat, serial : UInt32, x : Int32, y : Int32) : Bool
        @toplevel.show_window_menu(seat, serial, x, y)
        true
      end

      def destroy : Nil
        @decoration.try(&.destroy)
        @dialog.try(&.destroy)
        @toplevel.destroy
        @xdg_surface.destroy
      end
    end

    # :nodoc:
    class PopupShell < Shell
      # Position of the parent inside the window that hosts the popup.
      @origin : {Int32, Int32}

      # xdg_popup events collected until xdg_surface.configure completes them.
      private class Pending
        property position = {0, 0}
        property width = 0
        property height = 0
      end

      @app : App
      @xdg_surface : Wayland::Protocol::XdgSurface
      @popup : Wayland::Protocol::XdgPopup
      @token = 0_u32
      getter? grabbed = false

      def initialize(@app : App, surface : Wayland::Protocol::WlSurface, role : Role::Popup, size : {Int32, Int32}, link : ShellLink)
        pending = Pending.new
        @xdg_surface = app.wm_base.get_xdg_surface(surface, app.handle) do |_, _, event|
          if event.is_a?(Wayland::Protocol::XdgSurface::Event::Configure)
            link.window.configure(ShellConfigure.new(event.serial, pending.width, pending.height, nil, Window::States::None,
              position: pending.position))
          end
        end
        host, x, y = role.parent.host
        @origin = {x, y}
        positioner = PopupShell.positioner(app, role.placement.shifted(x, y), size)
        @popup = @xdg_surface.get_popup(host.shell.xdg_surface, positioner, app.handle) do |_, _, event|
          case event
          when Wayland::Protocol::XdgPopup::Event::Configure
            pending.position = {event.x - x, event.y - y}
            pending.width = event.width
            pending.height = event.height
          when Wayland::Protocol::XdgPopup::Event::PopupDone
            link.window.dismiss
          end
        end
        positioner.destroy

        if role.passive?
          region = app.compositor.create_region(Wayland::NoopData.new)
          surface.set_input_region(region)
          region.destroy
        end
        host.shell.adopt(@popup)
        grab(host) if role.grab?
      end

      protected def self.positioner(app : App, placement : Placement, size : {Int32, Int32}) : Wayland::Protocol::XdgPositioner
        positioner = app.wm_base.create_positioner(Wayland::NoopData.new)
        placement.apply(positioner, size)
        positioner.set_reactive if positioner.version >= 3
        positioner
      end

      # A menu may only grab when the menu it was opened from does.
      private def grab(parent : Window) : Nil
        return if parent.role.is_a?(Role::Popup) && !parent.shell.grabbed?
        return unless latest = @app.latest_press
        @popup.grab(latest[0].proxy, latest[1].serial)
        @grabbed = true
      end

      def xdg_surface : Wayland::Protocol::XdgSurface?
        @xdg_surface
      end

      def ack(serial : UInt32) : Nil
        @xdg_surface.ack_configure(serial)
      end

      def resize(width : Int32, height : Int32) : Nil
        @xdg_surface.set_window_geometry(0, 0, width, height)
      end

      def place(placement : Placement, size : {Int32, Int32}) : Bool
        return false if @popup.version < 3
        positioner = PopupShell.positioner(@app, placement.shifted(*@origin), size)
        @popup.reposition(positioner, @token &+= 1)
        positioner.destroy
        true
      end

      def destroy : Nil
        @popup.destroy
        @xdg_surface.destroy
      end
    end

    # :nodoc:
    class LayerShell < Shell
      alias Anchor = Wayland::Protocol::ZwlrLayerSurfaceV1::Anchor

      # Version that added on-demand keyboard focus; older ones reject it.
      private ON_DEMAND_SINCE = 4

      @layer : Wayland::Protocol::ZwlrLayerSurfaceV1

      def initialize(app : App, surface : Wayland::Protocol::WlSurface, @role : Role::Layer, @size : {Int32, Int32}, link : ShellLink)
        shell = app.layer_shell || raise MissingProtocol.new("zwlr_layer_shell_v1")
        @layer = shell.get_layer_surface(surface, @role.output.try(&.proxy), @role.level, @role.namespace, app.handle) do |_, _, event|
          case event
          when Wayland::Protocol::ZwlrLayerSurfaceV1::Event::Configure
            link.window.configure(ShellConfigure.new(event.serial, event.width.to_i, event.height.to_i, nil, Window::States::None))
          when Wayland::Protocol::ZwlrLayerSurfaceV1::Event::Closed
            link.window.dismiss
          end
        end
        send_settings
      end

      def adjust(role : Role::Layer) : Bool
        if role.level != @role.level
          return false if @layer.version < Wayland::Protocol::ZwlrLayerSurfaceV1::REQ_SET_LAYER_SINCE
          @layer.set_layer(role.level)
        end
        @role = role
        send_settings
        true
      end

      # A size of 0 lets the compositor stretch the axis between its anchors.
      def request_size(width : Int32, height : Int32) : Bool
        @size = {width, height}
        @layer.set_size(@role.stretch_x? ? 0_u32 : width.to_u32, @role.stretch_y? ? 0_u32 : height.to_u32)
        true
      end

      def adopt(popup : Wayland::Protocol::XdgPopup) : Nil
        @layer.get_popup(popup)
      end

      def ack(serial : UInt32) : Nil
        @layer.ack_configure(serial)
      end

      def resize(width : Int32, height : Int32) : Nil
      end

      def destroy : Nil
        @layer.destroy
      end

      private def send_settings : Nil
        request_size(*@size)
        @layer.set_anchor(anchor(@role.anchors))
        @layer.set_exclusive_zone(@role.exclusive)
        left, right, top, bottom = @role.margins
        @layer.set_margin(top, right, bottom, left)
        @layer.set_keyboard_interactivity(keyboard)
      end

      private def anchor(sides : Sides) : Anchor
        anchor = Anchor::None
        anchor |= Anchor::Left if sides.left?
        anchor |= Anchor::Right if sides.right?
        anchor |= Anchor::Top if sides.top?
        anchor |= Anchor::Bottom if sides.bottom?
        anchor
      end

      private def keyboard : Role::Layer::Keyboard
        return Role::Layer::Keyboard::None if @role.keyboard.on_demand? && @layer.version < ON_DEMAND_SINCE
        @role.keyboard
      end
    end

    # :nodoc:
    class SubsurfaceShell < Shell
      @subsurface : Wayland::Protocol::WlSubsurface

      def initialize(app : App, surface : Wayland::Protocol::WlSurface, role : Role::Subsurface)
        subcompositor = app.subcompositor || raise MissingProtocol.new("wl_subcompositor")
        @subsurface = subcompositor.get_subsurface(surface, role.parent.surface, Wayland::NoopData.new)
        @subsurface.set_position(role.x, role.y)
        # Subsurfaces start synchronized. Without *sync*, frames must not wait
        # for the parent to draw.
        @subsurface.set_desync unless role.sync?
      end

      def sync=(value : Bool) : Nil
        value ? @subsurface.set_sync : @subsurface.set_desync
      end

      def stack(other : Wayland::Protocol::WlSurface, above : Bool) : Bool
        above ? @subsurface.place_above(other) : @subsurface.place_below(other)
        true
      end

      def configured? : Bool
        true
      end

      def move(x : Int32, y : Int32) : Bool
        @subsurface.set_position(x, y)
        true
      end

      def ack(serial : UInt32) : Nil
      end

      def resize(width : Int32, height : Int32) : Nil
      end

      def destroy : Nil
        @subsurface.destroy
      end
    end

    # :nodoc:
    class LockShell < Shell
      @screen : Wayland::Protocol::ExtSessionLockSurfaceV1

      def initialize(surface : Wayland::Protocol::WlSurface, role : Role::LockScreen, link : ShellLink)
        @screen = role.lock.surface(surface, role.output) do |event|
          link.window.configure(ShellConfigure.new(event.serial, event.width.to_i, event.height.to_i, nil, Window::States::None))
        end
      end

      # The protocol forbids a commit before the first configure is acked.
      def initial_commit? : Bool
        false
      end

      def ack(serial : UInt32) : Nil
        @screen.ack_configure(serial)
      end

      def resize(width : Int32, height : Int32) : Nil
      end

      def destroy : Nil
        @screen.destroy
      end
    end
  end
end
