import Foundation

/// The inline HTML tags the preview renders: `<br>` as a line break, and `<kbd>` with its closing tag as a key around
/// the inlines between them. Any other tag is shown as written.
///
/// Tags come from the block model's `.html` inlines, one tag each, so text that only spells a tag, as `\<br>` or
/// `&lt;kbd&gt;` does, is never taken for one.
enum InlineHTML {
  enum Tag: Equatable {
    /// `<br>`, `<br/>` or `<br />`.
    case lineBreak
    case keyOpen
    case keyClose
    /// Any other HTML, shown as written.
    case other
  }

  private static let lineBreak = try! NSRegularExpression(pattern: #"^<br\s*/?>$"#, options: [.caseInsensitive])
  private static let keyOpen = try! NSRegularExpression(pattern: #"^<kbd\s*>$"#, options: [.caseInsensitive])
  private static let keyClose = try! NSRegularExpression(pattern: #"^</kbd\s*>$"#, options: [.caseInsensitive])

  /// What the HTML of one `.html` inline is, in any letter case.
  static func tag(_ html: String) -> Tag {
    let range = NSRange(location: 0, length: (html as NSString).length)
    for (pattern, tag) in [(lineBreak, Tag.lineBreak), (keyOpen, .keyOpen), (keyClose, .keyClose)]
    where pattern.firstMatch(in: html, range: range) != nil {
      return tag
    }
    return .other
  }
}
