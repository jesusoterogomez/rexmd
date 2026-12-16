import AppKit
import RexmdDocument
import RexmdTerminal

/// Turns a document's source into the raw page's text, one source line at a time.
///
/// Each source line is one paragraph in the 13 pt monospaced font: a tab, the line's number right-aligned at the
/// gutter's edge in `muted`, a tab, then the line's text. Lines end where the parser ends them, at `\n`, `\r\n`
/// or `\r`, so line N here is line N of the block model. Long lines wrap with a hanging indent, so the wrapped
/// rows start at the text's edge, right of the gutter.
@MainActor
struct RawBuilder: PageTextBuilder {
  /// How a source line's text is drawn, from the block holding it.
  enum LineStyle: Int, CaseIterable {
    case plain, heading, code, muted
  }

  /// The source as UTF-8, split into lines as they are built.
  private let bytes: [UInt8]
  /// The byte where the next line starts.
  private var cursor = 0
  /// The number of the next line.
  private var nextLine = 1
  /// The style of each source line; line N is at index N - 1.
  private let lineStyles: [LineStyle]
  private let numberAttributes: [NSAttributedString.Key: Any]
  /// Attributes of a line's text, by `LineStyle.rawValue`.
  private let textAttributes: [[NSAttributedString.Key: Any]]

  private var output = NSMutableAttributedString()
  /// Characters handed out in earlier batches.
  private var offset = 0
  private var spans: [BlockSpan] = []

  let leadingPad: CGFloat = 0

  /// Columns between tab stops when a tab in the source is expanded to spaces, as in CommonMark.
  private static let tabWidth = 4

  init(document: Document, theme: Theme, typography: Typography) {
    bytes = Array(document.source.utf8)
    lineStyles = Self.lineStyles(of: document)

    let regular = typography.font(size: typography.codeSize, bold: false, italic: false, monospaced: true)
    let bold = typography.font(size: typography.codeSize, bold: true, italic: false, monospaced: true)
    // Wide enough for the largest line number; every digit is as wide as "0" in a monospaced font.
    let digits = String(max(1, document.lineCount)).count
    let numberWidth = NSAttributedString(string: String(repeating: "0", count: digits), attributes: [.font: regular])
      .size().width.rounded(.up)
    let textX = numberWidth + typography.gutterGap
    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = [
      NSTextTab(textAlignment: .right, location: numberWidth), NSTextTab(textAlignment: .left, location: textX),
    ]
    paragraph.headIndent = textX
    paragraph.lineSpacing = typography.lineSpacing
    paragraph.lineBreakMode = .byWordWrapping

    numberAttributes = [.font: regular, .foregroundColor: theme.muted.nsColor, .paragraphStyle: paragraph]
    textAttributes = LineStyle.allCases.map { style in
      let (font, color): (NSFont, RGB) =
        switch style {
        case .plain: (regular, theme.foreground)
        case .heading: (bold, theme.accent)
        case .code: (regular, theme.palette[2])
        case .muted: (regular, theme.muted)
        }
      return [.font: font, .foregroundColor: color.nsColor, .paragraphStyle: paragraph]
    }
  }

  var nextUnitFirstLine: Int? { cursor < bytes.count ? nextLine : nil }

  /// Builds the next source line as one paragraph.
  mutating func appendNextUnit() -> Int {
    let line = nextLine
    let start = cursor
    var end = start
    // Tabs, control characters and the characters TextKit breaks lines at (U+0085, U+2028, U+2029, whose UTF-8
    // starts with 0xC2 or 0xE2) need rewriting; most lines have none and are decoded as they are.
    var needsRewriting = false
    while end < bytes.count {
      let byte = bytes[end]
      if byte == 0x0A || byte == 0x0D { break }
      if byte < 0x20 || byte == 0x7F || byte == 0xC2 || byte == 0xE2 { needsRewriting = true }
      end += 1
    }
    cursor = end
    if cursor < bytes.count {
      let isCRLF = bytes[cursor] == 0x0D && cursor + 1 < bytes.count && bytes[cursor + 1] == 0x0A
      cursor += isCRLF ? 2 : 1
    }
    nextLine += 1

    var text = String(decoding: bytes[start..<end], as: UTF8.self)
    if needsRewriting { text = Self.displayable(text) }
    let number = "\t\(line)\t"
    let style = line <= lineStyles.count ? lineStyles[line - 1] : .plain
    let paragraph = NSMutableAttributedString(string: number + text + "\n", attributes: textAttributes[style.rawValue])
    paragraph.setAttributes(numberAttributes, range: NSRange(location: 0, length: number.utf16.count))
    let location = offset + output.length
    output.append(paragraph)
    spans.append(BlockSpan(characters: NSRange(location: location, length: paragraph.length), lines: LineRange(start: line, end: line)))
    return line
  }

  mutating func finishBatch() -> BuiltBatch {
    let batch = BuiltBatch(text: output, spans: spans, links: [])
    offset += output.length
    output = NSMutableAttributedString()
    spans = []
    return batch
  }

  /// `line` as it can be shown on one paragraph: tabs expanded to spaces up to the next multiple of `tabWidth`
  /// columns, counting a Unicode scalar as a column; C0 controls and DEL as their Control Pictures symbols, since
  /// TextKit treats some of them as line or container breaks; U+0085, U+2028 and U+2029 as a space.
  private static func displayable(_ line: String) -> String {
    var result = String.UnicodeScalarView()
    var column = 0
    for scalar in line.unicodeScalars {
      switch scalar.value {
      case 0x09:
        let spaces = tabWidth - column % tabWidth
        result.append(contentsOf: repeatElement(" ", count: spaces))
        column += spaces
        continue
      case 0x00..<0x20: result.append(Unicode.Scalar(0x2400 + scalar.value) ?? "\u{FFFD}")
      case 0x7F: result.append("\u{2421}")
      case 0x85, 0x2028, 0x2029: result.append(" ")
      default: result.append(scalar)
      }
      column += 1
    }
    return String(result)
  }

  /// The style of every source line, from one pass over the blocks and the blocks inside them. A block inside
  /// another overrides it on its lines, so a heading inside a quote is a heading.
  private static func lineStyles(of document: Document) -> [LineStyle] {
    var styles = [LineStyle](repeating: .plain, count: document.lineCount)
    func mark(_ lines: LineRange, _ style: LineStyle) {
      let first = max(lines.start, 1), last = min(lines.end, styles.count)
      guard first <= last else { return }
      for index in (first - 1)..<last { styles[index] = style }
    }
    func visit(_ blocks: [Block]) {
      for block in blocks {
        switch block.kind {
        case .heading: mark(block.lines, .heading)
        case .codeBlock: mark(block.lines, .code)
        case .frontMatter: mark(block.lines, .muted)
        case .blockQuote(let children), .alert(_, let children):
          mark(block.lines, .muted)
          visit(children)
        case .list(_, _, let items): for item in items { visit(item.blocks) }
        case .footnoteDefinition(_, let children): visit(children)
        case .paragraph, .table, .thematicBreak, .html: break
        }
      }
    }
    visit(document.blocks)
    return styles
  }
}
