/// Escape sequences that put the terminal into the viewer's modes and take it back out.
public enum TerminalModes {
  /// Alternate screen, hide cursor, line wrap off, mouse press/release, all mouse
  /// motion, SGR mouse encoding, SGR pixel coordinates, kitty keyboard
  /// disambiguation, colour scheme change notifications, bracketed paste, and Shift-click reported to the viewer
  /// (XTSHIFTESCAPE 1) rather than taken by the terminal for its own selection.
  public static let enter =
    "\u{1b}[?1049h"
    + "\u{1b}[?25l"
    + "\u{1b}[?7l"
    + "\u{1b}[?1000h"
    + "\u{1b}[?1003h"
    + "\u{1b}[?1006h"
    + "\u{1b}[?1016h"
    + "\u{1b}[>1u"
    + "\u{1b}[?2031h"
    + "\u{1b}[?2004h"
    + "\u{1b}[>1s"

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
    /// The pointing hand, over a link.
    case pointer
    /// The open hand, over what a drag moves (a wide diagram, the diagram viewer's picture).
    case grab
    /// The closed hand, while such a drag holds it.
    case grabbing
  }

  /// Sets the mouse pointer's shape over the pane (OSC 22). A terminal that does not know it ignores it.
  public static func pointerShape(_ shape: PointerShape) -> String {
    "\u{1b}]22;\(shape.rawValue)\u{1b}\\"
  }
}
