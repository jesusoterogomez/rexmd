/// Document text rewritten so TextKit lays it out as one line of a paragraph, as the raw page does for source lines.
///
/// TextKit ends a line or a paragraph at a vertical tab, a form feed, U+0085, U+2028 and U+2029, which would split a
/// paragraph the builder made and leave the next line without its paragraph's indents, and draws other control
/// characters as nothing. So controls show as their Control Pictures symbol (U+2400 and on, U+2421 for DEL) and the
/// three line separators as a space. The builder's own line breaks (`<br>` and hard breaks) are added apart from this.
enum DisplayText {
  /// Text in a paragraph: a tab, a line feed or a carriage return (from a raw HTML tag written over several lines) is a
  /// space, as in HTML.
  static func prose(_ text: String) -> String {
    rewritten(text, keepingTabs: false)
  }

  /// Code or raw HTML source: tabs and line feeds, which end its lines, are kept.
  static func code(_ text: String) -> String {
    rewritten(text, keepingTabs: true)
  }

  private static func rewritten(_ text: String, keepingTabs: Bool) -> String {
    // Most text has none of these: a control's UTF-8 is below 0x20 or 0x7F, and U+0085, U+2028 and U+2029 start with
    // 0xC2 or 0xE2.
    guard text.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F || $0 == 0xC2 || $0 == 0xE2 }) else { return text }
    var result = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x09 where keepingTabs, 0x0A where keepingTabs: result.append(scalar)
      case 0x09, 0x0A, 0x0D, 0x85, 0x2028, 0x2029: result.append(" ")
      case 0x00..<0x20: result.append(Unicode.Scalar(0x2400 + scalar.value) ?? "\u{FFFD}")
      case 0x7F: result.append("\u{2421}")
      default: result.append(scalar)
      }
    }
    return String(result)
  }
}
