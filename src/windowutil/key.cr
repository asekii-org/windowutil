module WindowUtil
  class Window
    # Keys by their XKB keysym. Letters are always the lowercase member, whether or
    # not Shift is held; a keysym without a member keeps its number as the value.
    enum Key : UInt32
      None = 0

      Space        = 0x20
      Apostrophe   = 0x27
      Comma        = 0x2c
      Minus        = 0x2d
      Period       = 0x2e
      Slash        = 0x2f
      Digit0       = 0x30
      Digit1       = 0x31
      Digit2       = 0x32
      Digit3       = 0x33
      Digit4       = 0x34
      Digit5       = 0x35
      Digit6       = 0x36
      Digit7       = 0x37
      Digit8       = 0x38
      Digit9       = 0x39
      Semicolon    = 0x3b
      Equal        = 0x3d
      BracketLeft  = 0x5b
      Backslash    = 0x5c
      BracketRight = 0x5d
      Grave        = 0x60
      A            = 0x61
      B            = 0x62
      C            = 0x63
      D            = 0x64
      E            = 0x65
      F            = 0x66
      G            = 0x67
      H            = 0x68
      I            = 0x69
      J            = 0x6a
      K            = 0x6b
      L            = 0x6c
      M            = 0x6d
      N            = 0x6e
      O            = 0x6f
      P            = 0x70
      Q            = 0x71
      R            = 0x72
      S            = 0x73
      T            = 0x74
      U            = 0x75
      V            = 0x76
      W            = 0x77
      X            = 0x78
      Y            = 0x79
      Z            = 0x7a

      BackSpace  = 0xff08
      Tab        = 0xff09
      Return     = 0xff0d
      Pause      = 0xff13
      ScrollLock = 0xff14
      Escape     = 0xff1b
      Compose    = 0xff20
      Home       = 0xff50
      Left       = 0xff51
      Up         = 0xff52
      Right      = 0xff53
      Down       = 0xff54
      PageUp     = 0xff55
      PageDown   = 0xff56
      End        = 0xff57
      Print      = 0xff61
      Insert     = 0xff63
      Menu       = 0xff67
      NumLock    = 0xff7f
      KpEnter    = 0xff8d
      KpMultiply = 0xffaa
      KpAdd      = 0xffab
      KpSubtract = 0xffad
      KpDecimal  = 0xffae
      KpDivide   = 0xffaf
      Kp0        = 0xffb0
      Kp1        = 0xffb1
      Kp2        = 0xffb2
      Kp3        = 0xffb3
      Kp4        = 0xffb4
      Kp5        = 0xffb5
      Kp6        = 0xffb6
      Kp7        = 0xffb7
      Kp8        = 0xffb8
      Kp9        = 0xffb9
      F1         = 0xffbe
      F2         = 0xffbf
      F3         = 0xffc0
      F4         = 0xffc1
      F5         = 0xffc2
      F6         = 0xffc3
      F7         = 0xffc4
      F8         = 0xffc5
      F9         = 0xffc6
      F10        = 0xffc7
      F11        = 0xffc8
      F12        = 0xffc9
      ShiftLeft  = 0xffe1
      ShiftRight = 0xffe2
      CtrlLeft   = 0xffe3
      CtrlRight  = 0xffe4
      CapsLock   = 0xffe5
      AltLeft    = 0xffe9
      AltRight   = 0xffea
      SuperLeft  = 0xffeb
      SuperRight = 0xffec
      Delete     = 0xffff

      # Returns the key for an XKB *keysym*.
      def self.from_keysym(keysym : UInt32) : Key
        new(0x41 <= keysym <= 0x5a ? keysym + 0x20 : keysym)
      end
    end

    # Modifier keys and locks in effect.
    @[Flags]
    enum Modifiers
      Shift
      Ctrl
      Alt
      Super
      CapsLock
      NumLock
      Hyper
      Meta
    end
  end
end
