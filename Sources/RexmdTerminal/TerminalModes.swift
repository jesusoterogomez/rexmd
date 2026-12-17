/// Escape sequences that put the terminal into the viewer's modes and take it back out.
public enum TerminalModes {
  /// Alternate screen, hide cursor, line wrap off, mouse press/release, all mouse
  /// motion, SGR mouse encoding, SGR pixel coordinates, kitty keyboard
  /// disambiguation, colour scheme change notifications, bracketed paste, and Shift-click reported to the viewer
  /// (XTSHIFTESCAPE 1) rather than taken by the terminal for its own selection.
  public static let enter = enter(keyFlags: 1)

  /// `enter` with the kitty keyboard protocol's progressive enhancement `keyFlags` (1 disambiguate, 2 event types, 4
  /// alternate keys, 8 all keys as escape codes, 16 associated text) instead of 1. `leave` pops whatever was pushed.
  public static func enter(keyFlags: Int) -> String {
    "\u{1b}[?1049h"
    + "\u{1b}[?25l"
    + "\u{1b}[?7l"
    + "\u{1b}[?1000h"
    + "\u{1b}[?1003h"
    + "\u{1b}[?1006h"
    + "\u{1b}[?1016h"
    + "\u{1b}[>\(keyFlags)u"
    + "\u{1b}[?2031h"
    + "\u{1b}[?2004h"
    + "\u{1b}[>1s"
  }

  /// The keyboard flags `REXMD_KEY_FLAGS` asks for (1 to 31), or 1 when it is unset or not one of them. For trying
  /// whether Rex hands keys it keeps for itself, such as Cmd-A, to a program that asks for every key (flag 8).
  public static func keyFlags(environment: [String: String]) -> Int {
    guard let text = environment["REXMD_KEY_FLAGS"], let flags = Int(text), (1...31).contains(flags) else { return 1 }
    return flags | 1
  }

  /// Deletes every image, puts the pointer back to its default shape (OSC 22, which a selection drag changes), then
  /// undoes each mode of `enter` in reverse order.
  public static let leave =
    Kitty.deleteEverything()
    + pointerShape(.default)
    + "\u{1b}[>0s"
    + "\u{1b}[?2004l"
    + "\u{1b}[?2031l"
    + "\u{1b}[<u"
    + "\u{1b}[?1016l"
    + "\u{1b}[?1006l"
    + "\u{1b}[?1003l"
    + "\u{1b}[?1000l"
    + "\u{1b}[?7h"
    + "\u{1b}[?25h"
    + "\u{1b}[?1049l"

  /// Mouse pointer shapes the viewer asks for, by their OSC 22 (CSS) names.
  public enum PointerShape: String, Sendable {
    case `default`
    /// The text I-beam.
    case text
  }

  /// Sets the mouse pointer's shape over the pane (OSC 22). A terminal that does not know it ignores it.
  public static func pointerShape(_ shape: PointerShape) -> String {
    "\u{1b}]22;\(shape.rawValue)\u{1b}\\"
  }
}
