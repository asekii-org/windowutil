module WindowUtil
  class Window
    # Pointer buttons by their evdev code. A code without a member keeps its number
    # as the value.
    enum MouseButton : UInt32
      Left    = 0x110
      Right   = 0x111
      Middle  = 0x112
      Side    = 0x113
      Extra   = 0x114
      Forward = 0x115
      Back    = 0x116
      Task    = 0x117
    end

    # Kind of tool used on a tablet.
    enum TabletToolKind : UInt32
      Pen      = 0x140
      Eraser   = 0x141
      Brush    = 0x142
      Pencil   = 0x143
      Airbrush = 0x144
      Finger   = 0x145
      Mouse    = 0x146
      Lens     = 0x147
    end

    # Axes a tablet tool can report besides its position.
    @[Flags]
    enum TabletFeatures
      Tilt
      Pressure
      Distance
      Rotation
      Slider
      Wheel
    end

    # Buttons on a tablet tool. Other values are Linux button codes.
    enum StylusButton : UInt32
      Lower  = 0x14b
      Upper  = 0x14c
      Third  = 0x149
      Left   = 0x110
      Right  = 0x111
      Middle = 0x112
    end

    # State of a tablet tool's axes. Axes the tool lacks stay 0.
    #
    # *pressure* and *distance* run from 0 to 1 and *slider* from -1 to 1.
    # Tilts and *rotation* are degrees.
    record TabletAxes,
      pressure = 0.0,
      distance = 0.0,
      tilt_x = 0.0,
      tilt_y = 0.0,
      rotation = 0.0,
      slider = 0.0

    # Device kind behind a scroll.
    enum ScrollSource
      Unknown
      Wheel
      Finger
      Continuous
      WheelTilt
    end

    # How a window holds the pointer while the pointer is over it.
    enum PointerMode
      # The pointer moves freely.
      Free
      # The pointer stays in place; only `Event::RelativeMotion` reports movement.
      Locked
      # The pointer cannot leave the window.
      Confined
    end

    # Events passed to `Window#on_event`.
    #
    # Positions are logical units relative to the window. Input events name the
    # `Seat` they came from; `Seat#modifiers` tells which modifiers are held.
    # Times are milliseconds from an arbitrary start, except in `RelativeMotion`.
    module Event
      # The popup or layer is about to close because the user left it, its parent went
      # away or the compositor closed it. `Window#on_close` can keep it open.
      record Dismissed

      record Resized, width : Int32, height : Int32
      record StatesChanged, states : States
      # The compositor now supports other actions for the window.
      record CapabilitiesChanged, capabilities : Capabilities

      # The compositor started or stopped drawing a title bar and border; see
      # `Window#decorated=`.
      record DecorationChanged, decorated : Bool
      # The window entered or left an output; see `Window#outputs`.
      record OutputsChanged
      record ScaleChanged, scale : Float64
      # The compositor showed the latest frame, at *time*. It is a good moment to
      # draw the next one.
      record FrameShown, time : UInt32

      record PointerEntered, seat : Seat, x : Float64, y : Float64
      # The pointer left the window. No release follows for buttons still held.
      record PointerLeft, seat : Seat
      record PointerMoved, seat : Seat, time : UInt32, x : Float64, y : Float64
      # *clicks* is 2 for a double click, 3 for a triple click and so on. See
      # `App#double_click_time`.
      record ButtonPressed, seat : Seat, time : UInt32, button : MouseButton, x : Float64, y : Float64, clicks : Int32 = 1
      record ButtonReleased, seat : Seat, time : UInt32, button : MouseButton, x : Float64, y : Float64

      # One scroll step. Positive values scroll right and down. *steps_x* and
      # *steps_y* count wheel notches and may be fractional; they are 0 for devices
      # without notches. *stopped* marks the end of a finger scroll, where kinetic
      # scrolling may start. *inverted* is set for natural scrolling.
      record Scrolled, seat : Seat, time : UInt32, x : Float64, y : Float64,
        dx : Float64, dy : Float64, steps_x : Float64, steps_y : Float64,
        source : ScrollSource, stopped : Bool, inverted : Bool

      record FocusGained, seat : Seat
      # The keyboard left the window. No release follows for keys still held.
      record FocusLost, seat : Seat

      # A key went down, or repeats when *repeated* is set. *text* is what the key
      # types, with compose sequences applied, and nil for keys that type nothing.
      # *code* is the evdev code of the physical key, *keysym* the XKB keysym
      # behind *key*. Modifiers can change both between press and release, so
      # track held keys by *code*.
      record KeyPressed, seat : Seat, time : UInt32, key : Key, text : String?,
        modifiers : Modifiers, code : UInt32, keysym : UInt32, repeated : Bool,
        base_keysym : UInt32 = 0_u32
      record KeyReleased, seat : Seat, time : UInt32, key : Key,
        modifiers : Modifiers, code : UInt32, keysym : UInt32,
        base_keysym : UInt32 = 0_u32
      record ModifiersChanged, seat : Seat, modifiers : Modifiers

      record TouchDown, seat : Seat, time : UInt32, id : Int32, x : Float64, y : Float64
      record TouchMoved, seat : Seat, time : UInt32, id : Int32, x : Float64, y : Float64
      record TouchUp, seat : Seat, time : UInt32, id : Int32
      # Contact ellipse of a touch point.
      record TouchShaped, seat : Seat, id : Int32, major : Float64, minor : Float64
      # Clockwise angle in degrees of a contact ellipse.
      record TouchTurned, seat : Seat, id : Int32, degrees : Float64
      # The compositor took over all touch points; undo what they started.
      record TouchCancelled, seat : Seat

      # The pointer device moved, even where the pointer itself could not. *time*
      # is in microseconds; *raw_dx* and *raw_dy* leave out pointer acceleration.
      record RelativeMotion, seat : Seat, time : UInt64, dx : Float64, dy : Float64, raw_dx : Float64, raw_dy : Float64

      # The compositor started or stopped enforcing `Window#pointer_mode`. *mode*
      # is the one now in force.
      record PointerModeChanged, seat : Seat, mode : PointerMode

      # Fingers started to swipe on a touchpad.
      record SwipeStarted, seat : Seat, time : UInt32, fingers : UInt32

      # The swipe moved by *dx* and *dy*.
      record SwipeMoved, seat : Seat, time : UInt32, dx : Float64, dy : Float64

      # The swipe ended. Undo its effect if *cancelled*.
      record SwipeEnded, seat : Seat, time : UInt32, cancelled : Bool

      # Fingers started to pinch or rotate on a touchpad.
      record PinchStarted, seat : Seat, time : UInt32, fingers : UInt32

      # The pinch moved. *scale* is relative to its start, *rotation* is in degrees
      # clockwise since the previous event.
      record PinchMoved, seat : Seat, time : UInt32, dx : Float64, dy : Float64, scale : Float64, rotation : Float64

      # The pinch ended. Undo its effect if *cancelled*.
      record PinchEnded, seat : Seat, time : UInt32, cancelled : Bool

      # Fingers rest on a touchpad without moving.
      record HoldStarted, seat : Seat, time : UInt32, fingers : UInt32

      # The hold ended. *cancelled* is set when it turned into another gesture.
      record HoldEnded, seat : Seat, time : UInt32, cancelled : Bool

      # A tablet tool came near the tablet over the window.
      record TabletEntered, seat : Seat, time : UInt32, tool : TabletTool, x : Float64, y : Float64, axes : TabletAxes
      record TabletLeft, seat : Seat, time : UInt32, tool : TabletTool

      # The tool moved or one of its axes changed.
      record TabletMoved, seat : Seat, time : UInt32, tool : TabletTool, x : Float64, y : Float64, axes : TabletAxes

      # The tip touched the tablet.
      record TabletPressed, seat : Seat, time : UInt32, tool : TabletTool, x : Float64, y : Float64, axes : TabletAxes
      record TabletReleased, seat : Seat, time : UInt32, tool : TabletTool, x : Float64, y : Float64, axes : TabletAxes
      record TabletButtonPressed, seat : Seat, time : UInt32, tool : TabletTool, button : StylusButton, x : Float64, y : Float64
      record TabletButtonReleased, seat : Seat, time : UInt32, tool : TabletTool, button : StylusButton, x : Float64, y : Float64

      # The wheel on the tool turned by *degrees*, or *clicks* detents.
      record TabletScrolled, seat : Seat, time : UInt32, tool : TabletTool, degrees : Float64, clicks : Int32

      # The controls of a tablet now act on the window.
      record PadEntered, seat : Seat, pad : TabletPad
      record PadLeft, seat : Seat, pad : TabletPad
      record PadButtonPressed, seat : Seat, time : UInt32, pad : TabletPad, button : Int32
      record PadButtonReleased, seat : Seat, time : UInt32, pad : TabletPad, button : Int32

      # A group of controls switched to another mode.
      record PadModeChanged, seat : Seat, time : UInt32, pad : TabletPad, group : Int32, mode : Int32

      # *angle* is in degrees clockwise from the top, nil once the finger lifts.
      record PadRingMoved, seat : Seat, time : UInt32, pad : TabletPad, ring : Int32, angle : Float64?, finger : Bool

      # *position* runs from 0 to 1, nil once the finger lifts.
      record PadStripMoved, seat : Seat, time : UInt32, pad : TabletPad, strip : Int32, position : Float64?, finger : Bool

      # *steps* counts detents and may be a fraction; positive is clockwise.
      record PadDialTurned, seat : Seat, time : UInt32, pad : TabletPad, dial : Int32, steps : Float64

      # Unfinished text of an input method changed; it replaces the one before.
      #
      # Show *text* at the cursor without storing it. It is empty when there is
      # none any more. *selection* is the byte range to mark in it, empty for a
      # plain cursor and nil for a hidden one.
      record PreeditChanged, seat : Seat, text : String, selection : Range(Int32, Int32)?

      # An input method removes *before* and *after* bytes around the cursor.
      record TextDeleted, seat : Seat, before : Int32, after : Int32

      # An input method inserts *text* at the cursor.
      #
      # `KeyPressed` never repeats this text, so insert both.
      record TextCommitted, seat : Seat, text : String

      # Something is dragged onto the window; it is refused until `DragOffer#accept`.
      record DragEntered, seat : Seat, drag : DragOffer, x : Float64, y : Float64

      # The drag moved within the window.
      record DragMoved, seat : Seat, drag : DragOffer, time : UInt32, x : Float64, y : Float64

      # The drag left the window or ended without a drop.
      record DragLeft, seat : Seat, drag : DragOffer

      # The accepted content was dropped; start reading it in the handler.
      record Dropped, seat : Seat, drag : DragOffer, x : Float64, y : Float64

      # A drag begun with `Window#begin_drag` is over.
      #
      # *action* is what the target did with the content: after `Move` the
      # origin should delete it, and none means the drag failed.
      record DragFinished, seat : Seat, action : DragActions

      # The target of a drag started here now takes *mime_type*, or nothing.
      record DragTargetChanged, seat : Seat, mime_type : String?

      # The compositor chose *action* for a drag started here.
      record DragActionChanged, seat : Seat, action : DragActions

      # The user released a drag started here; `DragFinished` follows when the target is done.
      record DragReleased, seat : Seat

      alias Pointer = PointerEntered | PointerLeft | PointerMoved | ButtonPressed | ButtonReleased | Scrolled | RelativeMotion | PointerModeChanged
      alias Keyboard = FocusGained | FocusLost | KeyPressed | KeyReleased | ModifiersChanged
      alias Touch = TouchDown | TouchMoved | TouchUp | TouchShaped | TouchTurned | TouchCancelled
      alias Gesture = SwipeStarted | SwipeMoved | SwipeEnded | PinchStarted | PinchMoved | PinchEnded | HoldStarted | HoldEnded
      alias Tablet = TabletEntered | TabletLeft | TabletMoved | TabletPressed | TabletReleased | TabletButtonPressed | TabletButtonReleased | TabletScrolled
      alias Pad = PadEntered | PadLeft | PadButtonPressed | PadButtonReleased | PadModeChanged | PadRingMoved | PadStripMoved | PadDialTurned
      alias Text = PreeditChanged | TextDeleted | TextCommitted
      alias Drag = DragEntered | DragMoved | DragLeft | Dropped | DragFinished | DragTargetChanged | DragActionChanged | DragReleased
      alias Any = Dismissed | Resized | StatesChanged | CapabilitiesChanged | DecorationChanged | OutputsChanged | ScaleChanged | FrameShown | Pointer | Gesture | Keyboard | Touch | Tablet | Pad | Text | Drag
    end
  end
end
