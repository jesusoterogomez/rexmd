import Foundation
import RexmdDocument

/// An HTML block read as GitHub shows the wrappers READMEs put around logos, badges and links, without a general HTML
/// parser: the wrapper tags (`<p>`, `<div>`, `<center>`, `<details>`) are hidden and start a new paragraph, `<h1>` to
/// `<h6>` make their content a heading and `<summary>` makes it bold, `<hr>` is a rule, `align="center"` centres, and
/// comments are hidden. The text between tags is shown as written (Markdown is not read in HTML), with entities decoded
/// and white space collapsed as a browser does; the inline tags `InlineHTML` renders are left among it as `.html`
/// inlines for the paragraph to render, or show as written.
///
/// A block holding any other tag, a comment that is not closed, or other markup (`<!DOCTYPE>`, `<?…?>`, CDATA, a `<`
/// that starts something like a tag but is not one) is not read: it is shown as source.
enum HTMLBlock {
  /// A wrapper or heading tag left open, which may reach past its block: Markdown between `<div align="center">` and
  /// `</div>` is centred too.
  struct Frame: Equatable {
    var name: String
    var isCentred: Bool
    /// Opened in the block being read; only those give a paragraph its `Role`.
    var isFromThisBlock: Bool
  }

  enum Role: Equatable {
    case text
    case heading(level: Int)
    case summary
  }

  enum Part: Equatable {
    /// A paragraph of `.text` and `.html` inlines.
    case paragraph([Inline], role: Role, isCentred: Bool)
    case rule
  }

  /// The most frames kept open; tags past them are hidden without one.
  static let maxFrames = 64

  private static let wrappers: Set<String> = ["p", "div", "center", "details"]
  private static let roles: [String: Role] = [
    "h1": .heading(level: 1), "h2": .heading(level: 2), "h3": .heading(level: 3), "h4": .heading(level: 4),
    "h5": .heading(level: 5), "h6": .heading(level: 6), "summary": .summary,
  ]

  /// The parts `html` shows, in order, given the frames left open by the HTML blocks before it, which it updates; nil
  /// when the block is not read, and `frames` is then left as it was. An open `<p>` ends with its block, as the next
  /// Markdown block would close it.
  static func parts(_ html: String, frames: inout [Frame]) -> [Part]? {
    guard let tokens = tokens(html) else { return nil }
    var reader = Reader(frames: frames.map { Frame(name: $0.name, isCentred: $0.isCentred, isFromThisBlock: false) })
    reader.read(tokens)
    while reader.frames.last?.name == "p" { reader.frames.removeLast() }
    frames = reader.frames.map { Frame(name: $0.name, isCentred: $0.isCentred, isFromThisBlock: false) }
    return reader.parts
  }

  // MARK: Tokens

  private enum Token {
    case text(String)
    /// A tag `InlineHTML` reads, as written.
    case inline(String)
    case open(String, isCentred: Bool)
    case close(String)
    case rule
  }

  private static let tagExpression = try! NSRegularExpression(pattern: InlineHTML.tagPattern)
  /// How far past a `<` a tag is looked for, so a stray `<` in a very long block costs little.
  private static let longestTag = 1 << 20

  private static func tokens(_ html: String) -> [Token]? {
    let text = html as NSString
    var tokens: [Token] = []
    var location = 0, textStart = 0
    func takeText(upTo end: Int) {
      if end > textStart { tokens.append(.text(text.substring(with: NSRange(location: textStart, length: end - textStart)))) }
    }
    while location < text.length {
      let less = text.range(of: "<", range: NSRange(location: location, length: text.length - location))
      guard less.location != NSNotFound else { break }
      let at = less.location
      let rest = NSRange(location: at, length: text.length - at)
      guard at + 1 < text.length else { break }
      let next = text.character(at: at + 1)
      if text.range(of: "<!--", options: .anchored, range: rest).location != NSNotFound {
        let end = text.range(of: "-->", range: NSRange(location: at + 2, length: text.length - at - 2))
        guard end.location != NSNotFound else { return nil }
        takeText(upTo: at)
        location = end.upperBound
        textStart = location
        continue
      }
      // `<!DOCTYPE>`, `<![CDATA[`, `<?…?>`.
      if next == 0x21 || next == 0x3F { return nil }
      let isLetter = (0x41...0x5A).contains(next) || (0x61...0x7A).contains(next)
      guard isLetter || next == 0x2F else {
        // A `<` that is text, as in `a < b`.
        location = at + 1
        continue
      }
      let window = NSRange(location: at, length: min(longestTag, text.length - at))
      guard let match = tagExpression.firstMatch(in: html, options: [.anchored], range: window),
        let token = token(text.substring(with: match.range))
      else { return nil }
      takeText(upTo: at)
      tokens.append(token)
      location = match.range.upperBound
      textStart = location
    }
    takeText(upTo: text.length)
    return tokens
  }

  /// The token of one tag, or nil when the block cannot be read with it.
  private static func token(_ tag: String) -> Token? {
    guard let parsed = InlineHTML.parse(tag) else { return nil }
    if wrappers.contains(parsed.name) || roles[parsed.name] != nil {
      if parsed.isClosing { return .close(parsed.name) }
      guard !parsed.isSelfClosing else { return nil }
      return .open(parsed.name, isCentred: parsed.attributes["align"]?.lowercased() == "center")
    }
    if parsed.name == "hr" { return parsed.isClosing ? nil : .rule }
    return InlineHTML.tag(tag) == .other ? nil : .inline(tag)
  }

  // MARK: Reading

  private struct Reader {
    var frames: [Frame]
    var parts: [Part] = []
    /// The paragraph being read, and its role and alignment, set when it started.
    var inlines: [Inline] = []
    var role = Role.text
    var isCentred = false
    /// Inline tags open at this point that have a closing tag further on, as written, with their names.
    var open: [(tag: String, name: String)] = []

    init(frames: [Frame]) {
      self.frames = frames
      startParagraph()
    }

    mutating func read(_ tokens: [Token]) {
      // Inline tags are paired across the whole block, wrappers aside, so a link around a `<div>` is a link on both
      // sides of it: each paragraph closes the tags still open at its end, and the next opens them again.
      let tags = tokens.map { token -> InlineHTML.Tag? in
        if case .inline(let tag) = token { InlineHTML.tag(tag) } else { nil }
      }
      let closes = InlineHTML.closingIndices(tags)
      var closing: [Int] = []
      for (index, token) in tokens.enumerated() {
        switch token {
        case .text(let text):
          inlines.append(.text(text))
        case .inline(let tag):
          inlines.append(.html(tag))
          if let close = closes[index], case .open(let name, _)? = tags[index] {
            open.append((tag, name))
            closing.append(close)
          } else if closing.last == index {
            closing.removeLast()
            open.removeLast()
          }
        case .open(let name, let centred):
          endParagraph()
          if frames.last?.name == "p" { frames.removeLast() }
          if frames.count < maxFrames { frames.append(Frame(name: name, isCentred: centred, isFromThisBlock: true)) }
          startParagraph()
        case .close(let name):
          endParagraph()
          if let position = frames.lastIndex(where: { $0.name == name }) { frames.removeSubrange(position...) }
          startParagraph()
        case .rule:
          endParagraph()
          if frames.last?.name == "p" { frames.removeLast() }
          parts.append(.rule)
          startParagraph()
        }
      }
      endParagraph()
    }

    mutating func startParagraph() {
      inlines = open.map { .html($0.tag) }
      role = frames.last { $0.isFromThisBlock && HTMLBlock.roles[$0.name] != nil }.flatMap { HTMLBlock.roles[$0.name] } ?? .text
      isCentred = frames.contains { $0.isCentred }
    }

    mutating func endParagraph() {
      let shown = HTMLBlock.tidied(inlines + open.reversed().map { .html("</\($0.name)>") })
      inlines = []
      if let shown { parts.append(.paragraph(shown, role: role, isCentred: isCentred)) }
    }
  }

  /// A paragraph's inlines with white space collapsed as a browser collapses it: each run a single space, none at the
  /// paragraph's ends or beside a line break, and line breaks before and after the paragraph's content dropped, with
  /// entities decoded after. Nil when nothing in it shows: no text and no image with alt text.
  private static func tidied(_ inlines: [Inline]) -> [Inline]? {
    var result: [Inline] = []
    var followsSpace = true
    var lastShown: Int?
    func trimTrailingSpace() {
      for index in result.indices.reversed() {
        switch result[index] {
        case .text(let text):
          if text.hasSuffix(" ") { result[index] = .text(String(text.dropLast())) }
          return
        case .html(let tag) where shows(tag) || InlineHTML.tag(tag) == .lineBreak:
          return
        default:
          continue
        }
      }
    }
    for inline in inlines {
      switch inline {
      case .text(let raw):
        var text = collapsed(raw)
        if followsSpace, text.hasPrefix(" ") { text.removeFirst() }
        guard !text.isEmpty else { continue }
        followsSpace = text.hasSuffix(" ")
        result.append(.text(text))
        if text != " " { lastShown = result.count - 1 }
      case .html(let tag) where InlineHTML.tag(tag) == .lineBreak:
        guard lastShown != nil else { continue }
        trimTrailingSpace()
        followsSpace = true
        result.append(inline)
      case .html(let tag):
        result.append(inline)
        if shows(tag) {
          followsSpace = false
          lastShown = result.count - 1
        }
      default:
        result.append(inline)
      }
    }
    guard let lastShown else { return nil }
    // Line breaks after the last text are dropped; closing tags after it stay.
    result = result.enumerated().filter { index, inline in
      guard index > lastShown, case .html(let tag) = inline else { return true }
      return InlineHTML.tag(tag) != .lineBreak
    }.map(\.element)
    trimTrailingSpace()
    return result.map { inline in
      if case .text(let text) = inline { .text(InlineHTML.decodingEntities(text)) } else { inline }
    }
  }

  /// Whether the inline tag shows something of its own: an image with alt text.
  private static func shows(_ tag: String) -> Bool {
    if case .image(let alt) = InlineHTML.tag(tag) { !alt.isEmpty } else { false }
  }

  /// `text` with each run of HTML white space (space, tab, line feed, form feed, carriage return) made one space.
  private static func collapsed(_ text: String) -> String {
    var result = ""
    var inSpace = false
    for scalar in text.unicodeScalars {
      if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{0C}" {
        if !inSpace { result.append(" ") }
        inSpace = true
      } else {
        result.unicodeScalars.append(scalar)
        inSpace = false
      }
    }
    return result
  }
}
