module WindowUtil
  class Window
    # Edges and corners, as `Placement` uses them.
    alias Side = Wayland::Protocol::XdgPositioner::Anchor
    # Ways to keep a popup on screen, per axis, as `Placement` uses them.
    alias Adjustment = Wayland::Protocol::XdgPositioner::ConstraintAdjustment

    # Where a popup opens, relative to a rectangle in its parent window.
    #
    # Coordinates are logical pixels from the parent's top left corner. A popup
    # that would leave the screen flips to the other side of the rectangle, then
    # slides along it.
    struct Placement
      # Returns the rectangle the popup is attached to, as x, y, width and height.
      getter rect : {Int32, Int32, Int32, Int32}
      # Returns the point of the rectangle the popup is attached to.
      getter anchor : Side
      # Returns the direction the popup extends in from that point.
      getter gravity : Side
      # Returns the distance the popup is shifted by.
      getter offset : {Int32, Int32}
      # Returns whether the popup may change sides to stay on screen.
      getter? flip : Bool
      # Returns whether the popup may shift to stay on screen.
      getter? slide : Bool
      # Returns the exact ways the popup may change to stay on screen, or nil if
      # `#flip?` and `#slide?` decide.
      getter adjust : Adjustment?

      def initialize(@rect : {Int32, Int32, Int32, Int32}, *, @anchor : Side = Side::BottomLeft,
                     @gravity : Side = Side::BottomRight, @offset : {Int32, Int32} = {0, 0},
                     @flip : Bool = true, @slide : Bool = true,
                     @adjust : Adjustment? = nil)
      end

      # Returns a placement with the popup's top left corner at *x*, *y*, as for a
      # context menu.
      def self.at(x : Int32, y : Int32) : self
        new({x, y, 1, 1}, anchor: Side::TopLeft)
      end

      # Returns a placement under a rectangle, as for a drop-down menu.
      def self.below(x : Int32, y : Int32, width : Int32, height : Int32, *, gap : Int32 = 0) : self
        new({x, y, width, height}, offset: {0, gap})
      end

      # Returns a placement to the right of a rectangle, as for a submenu.
      def self.beside(x : Int32, y : Int32, width : Int32, height : Int32, *, gap : Int32 = 0) : self
        new({x, y, width, height}, anchor: Side::TopRight, offset: {gap, 0})
      end

      # :nodoc:
      # Returns the placement with its rectangle moved by *dx* and *dy*.
      def shifted(dx : Int32, dy : Int32) : Placement
        x, y, width, height = @rect
        Placement.new({x + dx, y + dy, width, height}, anchor: @anchor, gravity: @gravity, offset: @offset,
          flip: @flip, slide: @slide, adjust: @adjust)
      end

      # :nodoc:
      def apply(positioner : Wayland::Protocol::XdgPositioner, size : {Int32, Int32}) : Nil
        x, y, width, height = @rect
        positioner.set_size(*size)
        # An empty rectangle is a protocol error.
        positioner.set_anchor_rect(x, y, Math.max(width, 1), Math.max(height, 1))
        positioner.set_anchor(@anchor)
        positioner.set_gravity(Wayland::Protocol::XdgPositioner::Gravity.new(@gravity.value))
        positioner.set_offset(*@offset)
        positioner.set_constraint_adjustment(adjustment)
      end

      private def adjustment : Adjustment
        if adjust = @adjust
          return adjust
        end
        bits = Adjustment::None
        bits |= Adjustment::SlideX | Adjustment::SlideY if @slide
        bits |= Adjustment::FlipX | Adjustment::FlipY if @flip
        bits
      end
    end
  end
end
