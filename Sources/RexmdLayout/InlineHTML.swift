import Foundation

/// The inline HTML tags the preview renders, as GitHub renders them: `<br>` breaks the line; `<b>`, `<i>`, `<s>`, `<u>`,
/// `<code>`, `<kbd>`, `<mark>`, `<small>`, `<sub>`, `<sup>` and their synonyms style what lies up to their closing tag;
/// `<a href>` is a link; `<img>` shows its alt text, never its image; comments and `<source>` show nothing. Any other
/// tag, and a styling tag without its closing tag, is shown as written.
///
/// Tags come from the block model's `.html` inlines, one tag each, so text that only spells a tag, as `\<br>` or
/// `&lt;kbd&gt;` does, is never taken for one. Of a tag's attributes only `href` and `alt` are read.
enum InlineHTML {
  /// How a pair of tags styles the inlines between them.
  enum Style: Equatable {
    case bold, italic, strikethrough, underline, code, key, mark, small, sub, sup
    /// `<a>`: a link to its `href`, entities decoded, or its content alone when it has none.
    case link(String?)
    /// `<picture>`: its content, unstyled.
    case plain
  }

  enum Tag: Equatable {
    /// `<br>`, `<br/>` or `<br />`.
    case lineBreak
    /// A comment or a `<source>` tag, which show nothing.
    case hidden
    /// `<img>`: its alt text, entities decoded; empty without one.
    case image(alt: String)
    /// A tag that styles the inlines up to its closing tag; `name` is in lower case.
    case open(name: String, Style)
    /// The closing tag of an `open` one.
    case close(name: String)
    /// Any other HTML, shown as written.
    case other
  }

  /// A tag read: its name in lower case, and its attributes by lower-case name with entities decoded, the first of a
  /// name kept.
  struct Parsed: Equatable {
    var name: String
    var isClosing = false
    var isSelfClosing = false
    var attributes: [String: String] = [:]
  }

  /// The most tag pairs nested inside each other that are rendered; deeper ones are shown as written, so building
  /// never recurses without end.
  static let maxDepth = 32

  private static let styles: [String: Style] = [
    "b": .bold, "strong": .bold, "i": .italic, "em": .italic, "s": .strikethrough, "del": .strikethrough,
    "strike": .strikethrough, "u": .underline, "ins": .underline, "code": .code, "kbd": .key, "mark": .mark,
    "small": .small, "sub": .sub, "sup": .sup, "picture": .plain,
  ]

  /// An opening or closing tag, whole, as CommonMark reads raw HTML.
  static let tagPattern =
    #"<[A-Za-z][A-Za-z0-9-]*(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*(?:\s*=\s*(?:[^\s"'=<>`]+|'[^']*'|"[^"]*"))?)*\s*/?>|</[A-Za-z][A-Za-z0-9-]*\s*>"#
  private static let tagExpression = try! NSRegularExpression(pattern: "^(?:" + tagPattern + ")$")
  private static let nameExpression = try! NSRegularExpression(pattern: #"^</?([A-Za-z][A-Za-z0-9-]*)"#)
  private static let attributeExpression = try! NSRegularExpression(
    pattern: #"\s([A-Za-z_:][A-Za-z0-9_.:-]*)(?:\s*=\s*(?:([^\s"'=<>`]+)|'([^']*)'|"([^"]*)"))?"#)

  /// The tag `html` is, or nil when it is not one opening or closing tag.
  static func parse(_ html: String) -> Parsed? {
    let text = html as NSString
    let whole = NSRange(location: 0, length: text.length)
    guard tagExpression.firstMatch(in: html, range: whole) != nil,
      let name = nameExpression.firstMatch(in: html, range: whole)
    else { return nil }
    var parsed = Parsed(name: text.substring(with: name.range(at: 1)).lowercased())
    parsed.isClosing = html.hasPrefix("</")
    guard !parsed.isClosing else { return parsed }
    parsed.isSelfClosing = html.dropLast().hasSuffix("/")
    let rest = NSRange(location: name.range.upperBound, length: text.length - name.range.upperBound)
    for match in attributeExpression.matches(in: html, range: rest) {
      let key = text.substring(with: match.range(at: 1)).lowercased()
      guard parsed.attributes[key] == nil else { continue }
      let value = (2...4).lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }
      parsed.attributes[key] = value.map { decodingEntities(text.substring(with: $0)) } ?? ""
    }
    return parsed
  }

  /// What the HTML of one `.html` inline is, in any letter case.
  static func tag(_ html: String) -> Tag {
    if html.hasPrefix("<!--") && html.hasSuffix("-->") { return .hidden }
    guard let parsed = parse(html) else { return .other }
    if parsed.isClosing {
      return parsed.name == "a" || styles[parsed.name] != nil ? .close(name: parsed.name) : .other
    }
    switch parsed.name {
    case "br": return .lineBreak
    case "img": return .image(alt: parsed.attributes["alt"] ?? "")
    case "source": return .hidden
    default: break
    }
    guard !parsed.isSelfClosing else { return .other }
    if parsed.name == "a" { return .open(name: "a", .link(parsed.attributes["href"])) }
    return styles[parsed.name].map { .open(name: parsed.name, $0) } ?? .other
  }

  /// For each opening tag in `tags` that has a closing tag, the index of that closing tag. `nil` entries are inlines
  /// that are not HTML. Pairs nest: a closing tag closes the innermost open tag of its name, and the tags opened inside
  /// that one and still open are left without a pair. So `<b><i>x</b></i>` pairs only the `b`s.
  static func closingIndices(_ tags: [Tag?]) -> [Int: Int] {
    var closes: [Int: Int] = [:]
    var stack: [(name: String, index: Int)] = []
    var openCounts: [String: Int] = [:]
    for (index, tag) in tags.enumerated() {
      switch tag {
      case .open(let name, _)?:
        stack.append((name, index))
        openCounts[name, default: 0] += 1
      case .close(let name)?:
        guard openCounts[name, default: 0] > 0, let position = stack.lastIndex(where: { $0.name == name }) else { continue }
        closes[stack[position].index] = index
        for entry in stack[position...] { openCounts[entry.name, default: 0] -= 1 }
        stack.removeSubrange(position...)
      default:
        continue
      }
    }
    return closes
  }

  // MARK: Entities

  private static let entityExpression = try! NSRegularExpression(
    pattern: #"&(?:#([0-9]{1,7})|#[xX]([0-9A-Fa-f]{1,6})|([A-Za-z][A-Za-z0-9]{1,31}));"#)

  private static let namedEntities: [String: String] = [
    "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "ensp": "\u{2002}",
    "emsp": "\u{2003}", "thinsp": "\u{2009}", "copy": "©", "reg": "®", "trade": "™", "mdash": "—", "ndash": "–",
    "hellip": "…", "middot": "·", "bull": "•", "laquo": "«", "raquo": "»", "times": "×", "deg": "°", "rarr": "→",
    "larr": "←", "harr": "↔", "uarr": "↑", "darr": "↓", "check": "✓", "star": "☆", "hearts": "♥", "zwj": "\u{200D}",
    "zwnj": "\u{200C}",
  ]

  /// `text` with its character references decoded, as a browser reads them in HTML text and attribute values: numeric
  /// ones and the common named ones. Any other stays as written; a NUL or a code point that is not a character
  /// becomes U+FFFD.
  static func decodingEntities(_ text: String) -> String {
    guard text.contains("&") else { return text }
    let source = text as NSString
    var result = ""
    var last = 0
    for match in entityExpression.matches(in: text, range: NSRange(location: 0, length: source.length)) {
      let replacement: String?
      if match.range(at: 1).location != NSNotFound {
        replacement = character(UInt32(source.substring(with: match.range(at: 1))))
      } else if match.range(at: 2).location != NSNotFound {
        replacement = character(UInt32(source.substring(with: match.range(at: 2)), radix: 16))
      } else {
        replacement = namedEntities[source.substring(with: match.range(at: 3))]
      }
      guard let replacement else { continue }
      result += source.substring(with: NSRange(location: last, length: match.range.location - last)) + replacement
      last = match.range.upperBound
    }
    return result + source.substring(from: last)
  }

  private static func character(_ value: UInt32?) -> String {
    guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return "\u{FFFD}" }
    return String(Character(scalar))
  }
}
