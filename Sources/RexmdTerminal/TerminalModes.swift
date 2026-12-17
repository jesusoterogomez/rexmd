/// Escape sequences that put the terminal into the viewer's modes and take it back out.
public enum TerminalModes {
  /// Alternate screen, hide cursor, line wrap off, mouse press/release, all mouse
  /// motion, SGR mouse encoding, SGR pixel coordinates, kitty keyboard
  /// disambiguation, colour scheme change notifications, bracketed paste.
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

  /// Deletes every image, then undoes each mode of `enter` in reverse order.
  public static let leave =
    Kitty.deleteEverything()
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
}
