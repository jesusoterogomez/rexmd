import Foundation

/// The inline HTML the preview renders: `<br>` as a line break and `<kbd>…</kbd>` as a key. Any other tag, and a
/// `<kbd>` with no closing tag in the same run of text, stays as written.
///
/// The block model joins inline HTML onto the text around it, so tags are found in text runs. A run ends at
/// emphasis, a link, inline code or a line break, so a `<kbd>` closed only after one of those is shown as written.
/// Text that spells out a tag with escapes or entities looks the same as the tag and is rendered as one too.
enum InlineHTML {
  enum Piece: Equatable {
    case text(String)
    case lineBreak
    /// The text between `<kbd>` and `</kbd>`.
    case key(String)
  }

  /// `<br>`, `<br/>` or `<br />`, or a `<kbd>` and its closing tag with the text between in group 1, in any case.
  private static let tags = try! NSRegularExpression(
    pattern: #"<br\s*/?>|<kbd\s*>(.*?)</kbd\s*>"#, options: [.caseInsensitive])

  /// `text` split into plain text, line breaks and keys, in order.
  static func pieces(of text: String) -> [Piece] {
    guard text.contains("<") else { return [.text(text)] }
    let string = text as NSString
    var pieces: [Piece] = [], position = 0
    for match in tags.matches(in: text, range: NSRange(location: 0, length: string.length)) {
      if match.range.location > position {
        pieces.append(.text(string.substring(with: NSRange(location: position, length: match.range.location - position))))
      }
      let key = match.range(at: 1)
      pieces.append(key.location == NSNotFound ? .lineBreak : .key(string.substring(with: key)))
      position = match.range.upperBound
    }
    if position < string.length { pieces.append(.text(string.substring(from: position))) }
    return pieces
  }
}
