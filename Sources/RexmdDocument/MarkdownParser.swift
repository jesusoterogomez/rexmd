import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// Parses Markdown into blocks. The bytes are decoded as UTF-8, with invalid bytes replaced by U+FFFD
/// and a leading byte order mark removed.
public func parseMarkdown(_ data: Data) -> Document {
  var source = String(decoding: data, as: UTF8.self)
  if source.unicodeScalars.first == "\u{FEFF}" {
    source = String(source.unicodeScalars.dropFirst())
  }
  var blocks: [Block] = []
  var body = Substring(source)
  var lineOffset = 0
  if let frontMatter = FrontMatter(splitting: source) {
    blocks.append(Block(kind: .frontMatter(frontMatter.entries), lines: LineRange(start: 1, end: frontMatter.lineCount)))
    body = frontMatter.body
    lineOffset = frontMatter.lineCount
  }
  let blankLines = blankLineFlags(source)
  var converter = CmarkConverter(lineOffset: lineOffset, blankLines: blankLines)
  blocks += converter.parse(body)
  return Document(blocks: blocks, source: source, lineCount: blankLines.count)
}

/// One flag per line of `text`, true when the line holds only spaces and tabs. Lines end the way they do
/// in cmark, at `\n`, `\r\n` or `\r`, and a last line without a line ending counts.
private func blankLineFlags(_ text: String) -> [Bool] {
  var flags: [Bool] = []
  var isBlank = true
  var lineHasBytes = false
  var previous: UInt8 = 0
  for byte in text.utf8 {
    switch byte {
    case UInt8(ascii: "\n"):
      if previous != UInt8(ascii: "\r") { flags.append(isBlank) }
      isBlank = true
      lineHasBytes = false
    case UInt8(ascii: "\r"):
      flags.append(isBlank)
      isBlank = true
      lineHasBytes = false
    case UInt8(ascii: " "), UInt8(ascii: "\t"):
      lineHasBytes = true
    default:
      isBlank = false
      lineHasBytes = true
    }
    previous = byte
  }
  if lineHasBytes { flags.append(isBlank) }
  return flags
}

private typealias Node = UnsafeMutablePointer<cmark_node>

/// Runs cmark-gfm on the Markdown body and converts its tree into blocks.
///
/// The conversion recurses once per nesting level, so nesting is capped to keep a small hostile file from
/// overflowing the stack. Blocks and the inlines inside them share one depth count. A node at
/// `maxDepth` is not descended into: a block becomes a paragraph of its text, an inline becomes text.
private struct CmarkConverter {
  static let maxDepth = 64

  /// Lines removed above the body (the front matter), added to every line cmark reports.
  let lineOffset: Int
  /// `blankLines[n - 1]` tells whether line `n` of the whole source is blank.
  let blankLines: [Bool]
  var slugger = Slugger()
  /// The Markdown body cmark reads, for reading task boxes from the source; its bytes and where each of its lines
  /// starts are found when the first task item is met.
  private var body: Substring = ""
  private var bodyBytes: [UInt8] = []
  private var bodyLineStarts: [Int] = []
  /// Block quotes around the block being converted.
  private var quoteDepth = 0

  init(lineOffset: Int, blankLines: [Bool]) {
    self.lineOffset = lineOffset
    self.blankLines = blankLines
  }

  mutating func parse(_ body: Substring) -> [Block] {
    self.body = body
    cmark_gfm_core_extensions_ensure_registered()
    guard let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES) else { return [] }
    defer { cmark_parser_free(parser) }
    for name in ["table", "strikethrough", "tasklist", "autolink"] {
      if let extensionPointer = cmark_find_syntax_extension(name) {
        cmark_parser_attach_syntax_extension(parser, extensionPointer)
      }
    }
    var text = String(body)
    text.withUTF8 { bytes in
      bytes.withMemoryRebound(to: CChar.self) { cmark_parser_feed(parser, $0.baseAddress, $0.count) }
    }
    guard let root = cmark_parser_finish(parser) else { return [] }
    defer { cmark_node_free(root) }
    return blocks(in: root, depth: 0)
  }

  private mutating func blocks(in parent: Node, depth: Int) -> [Block] {
    var result: [Block] = []
    var previousHasNoLines = false
    for node in children(of: parent) {
      guard let block = block(node, depth: depth) else {
        previousHasNoLines = false
        continue
      }
      // When a paragraph runs straight into a table, cmark-gfm moves the lines above the header row into a
      // new paragraph with line 0. They run from where the table node starts to the line above its header.
      if previousHasNoLines, typeString(node) == "table", case .paragraph = result.last?.kind {
        result[result.count - 1].lines = LineRange(
          start: Int(cmark_node_get_start_line(node)) + lineOffset,
          end: block.lines.start - 1
        )
      }
      previousHasNoLines = cmark_node_get_start_line(node) == 0
      result.append(block)
    }
    return result
  }

  private mutating func block(_ node: Node, depth: Int) -> Block? {
    let kind: Block.Kind
    if depth >= Self.maxDepth {
      let text = textContent(node, keepingImageText: true)
      guard !text.isEmpty else { return nil }
      return Block(kind: .paragraph([.text(text)]), lines: lineRange(node))
    }
    switch cmark_node_get_type(node) {
    case CMARK_NODE_PARAGRAPH:
      let content = inlines(in: node, depth: depth)
      kind = displayMath(node, content).map { .codeBlock(language: "math", text: $0) } ?? .paragraph(content)
    case CMARK_NODE_HEADING:
      kind = .heading(
        level: Int(cmark_node_get_heading_level(node)),
        content: inlines(in: node, depth: depth),
        slug: slugger.slug(textContent(node))
      )
    case CMARK_NODE_CODE_BLOCK:
      let language = string(cmark_node_get_fence_info(node)).split(whereSeparator: \.isWhitespace).first.map(String.init)
      kind = .codeBlock(language: language, text: droppingFinalNewline(literal(node)))
    case CMARK_NODE_HTML_BLOCK:
      kind = .html(droppingTrailingBlankLines(literal(node)))
    case CMARK_NODE_BLOCK_QUOTE:
      quoteDepth += 1
      defer { quoteDepth -= 1 }
      kind = quoteOrAlert(blocks(in: node, depth: depth + 1))
    case CMARK_NODE_LIST:
      let ordered = cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
      let items = children(of: node).map { item in
        ListItem(
          checked: typeString(item) == "tasklist" ? isTicked(item) : nil,
          blocks: blocks(in: item, depth: depth + 1)
        )
      }
      kind = .list(ordered: ordered, start: ordered ? Int(cmark_node_get_list_start(node)) : 1, items: items)
    case CMARK_NODE_THEMATIC_BREAK:
      kind = .thematicBreak
    case CMARK_NODE_FOOTNOTE_DEFINITION:
      kind = .footnoteDefinition(label: literal(node), blocks: blocks(in: node, depth: depth + 1))
    default:
      guard typeString(node) == "table" else { return nil }
      kind = .table(table(node, depth: depth))
    }
    return Block(kind: kind, lines: lineRange(node))
  }

  /// The node's lines counted from the top of the file. cmark ends a block that a later line closes (a list,
  /// a rule) on the line before that one, so blank lines in between are trimmed off. A fenced code block is
  /// kept whole: when its fence is never closed, trailing blank lines are part of its text.
  private func lineRange(_ node: Node) -> LineRange {
    var start = Int(cmark_node_get_start_line(node)) + lineOffset
    var end = Int(cmark_node_get_end_line(node)) + lineOffset
    var fenceLength: Int32 = 0, fenceOffset: Int32 = 0, fenceCharacter: CChar = 0
    let isFencedCode = cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK
      && cmark_node_get_fenced(node, &fenceLength, &fenceOffset, &fenceCharacter) != 0
    if !isFencedCode {
      while end > start, end <= blankLines.count, blankLines[end - 1] { end -= 1 }
    }
    if typeString(node) == "table" {
      // A table node keeps the start line of the paragraph it grew out of, which can begin above the header
      // row. The header row is the line above the delimiter row, which is the line above the first body row,
      // or the table's last line when there are no body rows.
      let bodyRow = children(of: node).first { cmark_gfm_extensions_get_table_row_is_header($0) == 0 }
      let delimiterLine = bodyRow.map { Int(cmark_node_get_start_line($0)) + lineOffset - 1 } ?? end
      start = delimiterLine - 1
    }
    return LineRange(start: start, end: end)
  }

  /// Whether a task list item's box is ticked, read from the item's first line in the source: its marker, spaces, then
  /// `[x]` or `[X]`. cmark-gfm's own flag is set when `[x]` appears anywhere on that line, so `- [ ] see [x]` would
  /// read as done; it is used only when the line does not read as a task.
  private mutating func isTicked(_ item: Node) -> Bool {
    let flag = cmark_gfm_extensions_get_tasklist_item_checked(item)
    readBodyLines()
    let line = Int(cmark_node_get_start_line(item)), column = Int(cmark_node_get_start_column(item))
    guard line >= 1, line <= bodyLineStarts.count, column >= 1 else { return flag }
    let end = line < bodyLineStarts.count ? bodyLineStarts[line] : bodyBytes.count
    var index = bodyLineStarts[line - 1] + column - 1
    func byte(at offset: Int) -> UInt8? { offset < end ? bodyBytes[offset] : nil }
    guard let first = byte(at: index) else { return flag }
    if first == UInt8(ascii: "-") || first == UInt8(ascii: "+") || first == UInt8(ascii: "*") {
      index += 1
    } else {
      while let digit = byte(at: index), digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "9") { index += 1 }
      guard let delimiter = byte(at: index), delimiter == UInt8(ascii: ".") || delimiter == UInt8(ascii: ")") else {
        return flag
      }
      index += 1
    }
    while let space = byte(at: index), space == UInt8(ascii: " ") || space == UInt8(ascii: "\t") { index += 1 }
    guard byte(at: index) == UInt8(ascii: "["), let mark = byte(at: index + 1), byte(at: index + 2) == UInt8(ascii: "]")
    else { return flag }
    return mark == UInt8(ascii: "x") || mark == UInt8(ascii: "X")
  }

  /// Fills `bodyBytes` and `bodyLineStarts` the first time they are needed.
  private mutating func readBodyLines() {
    guard bodyLineStarts.isEmpty else { return }
    bodyBytes = Array(body.utf8)
    bodyLineStarts = Self.lineStarts(of: bodyBytes)
  }

  /// The source between the `$$` that open and close a paragraph, for a paragraph that is display math as GitHub writes
  /// it: shown as code, so the TeX keeps the backslashes, underscores and asterisks Markdown would read. `nil` for any
  /// other paragraph, and for one in a block quote, whose lines carry the quote's markers.
  ///
  /// The paragraph's lines are read from the source: the first from where cmark starts the paragraph, the others
  /// without the indent a list item gives them.
  private mutating func displayMath(_ node: Node, _ content: [Inline]) -> String? {
    guard quoteDepth == 0, case .text(let first)? = content.first, first.hasPrefix("$$"),
      case .text(let last)? = content.last, last.hasSuffix("$$")
    else { return nil }
    readBodyLines()
    let startLine = Int(cmark_node_get_start_line(node)), endLine = Int(cmark_node_get_end_line(node))
    let indent = Int(cmark_node_get_start_column(node)) - 1
    guard startLine >= 1, endLine >= startLine, endLine <= bodyLineStarts.count, indent >= 0 else { return nil }
    var lines: [String] = []
    for line in startLine...endLine {
      var start = bodyLineStarts[line - 1]
      var end = line < bodyLineStarts.count ? bodyLineStarts[line] : bodyBytes.count
      while end > start, bodyBytes[end - 1] == UInt8(ascii: "\n") || bodyBytes[end - 1] == UInt8(ascii: "\r") { end -= 1 }
      if line == startLine {
        start = min(start + indent, end)
      } else {
        var skipped = 0
        while skipped < indent, start < end, bodyBytes[start] == UInt8(ascii: " ") || bodyBytes[start] == UInt8(ascii: "\t") {
          start += 1
          skipped += 1
        }
      }
      lines.append(String(decoding: bodyBytes[start..<end], as: UTF8.self))
    }
    let source = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard source.count > 4, source.hasPrefix("$$"), source.hasSuffix("$$") else { return nil }
    let math = source.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
    return math.isEmpty || math.contains("$$") ? nil : math
  }

  /// Where each line of `bytes` starts. Lines end at `\n`, `\r\n` or `\r`, as in cmark.
  private static func lineStarts(of bytes: [UInt8]) -> [Int] {
    var starts = [0]
    var index = 0
    while index < bytes.count {
      let byte = bytes[index]
      index += 1
      if byte == UInt8(ascii: "\r"), index < bytes.count, bytes[index] == UInt8(ascii: "\n") { index += 1 }
      if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") { starts.append(index) }
    }
    return starts
  }

  /// A block quote whose first paragraph starts with `[!KIND]` is an alert; the marker is removed.
  private func quoteOrAlert(_ children: [Block]) -> Block.Kind {
    guard case .paragraph(var content)? = children.first?.kind,
          case .text(let text)? = content.first,
          text.hasPrefix("[!"),
          let close = text.firstIndex(of: "]"),
          let alertKind = AlertKind(rawValue: text[text.index(text.startIndex, offsetBy: 2)..<close].lowercased())
    else { return .blockQuote(children) }

    let rest = text[text.index(after: close)...].drop { $0 == " " || $0 == "\t" }
    var removedMarkerLine = false
    if rest.isEmpty {
      content.removeFirst()
      if content.first == .softBreak || content.first == .lineBreak {
        content.removeFirst()
        removedMarkerLine = true
      }
    } else {
      content[0] = .text(String(rest))
    }
    var blocks = children
    if content.isEmpty {
      blocks.removeFirst()
    } else {
      blocks[0].kind = .paragraph(content)
      if removedMarkerLine { blocks[0].lines.start += 1 }
    }
    return .alert(alertKind, blocks)
  }

  private func table(_ node: Node, depth: Int) -> TableData {
    let columns = Int(cmark_gfm_extensions_get_table_columns(node))
    let markers = cmark_gfm_extensions_get_table_alignments(node)
    let alignments = (0..<columns).map { column -> TableAlignment in
      switch markers?[column] {
      case UInt8(ascii: "c"): .center
      case UInt8(ascii: "r"): .right
      default: .left
      }
    }
    var header: [[Inline]] = []
    var rows: [[[Inline]]] = []
    for row in children(of: node) {
      let cells = children(of: row).map { inlines(in: $0, depth: depth) }
      if cmark_gfm_extensions_get_table_row_is_header(row) != 0 {
        header = cells
      } else {
        rows.append(cells)
      }
    }
    return TableData(header: header, rows: rows, alignments: alignments)
  }

  /// The inlines inside `parent`, where `depth` is the nesting depth of those inlines.
  private func inlines(in parent: Node, depth: Int) -> [Inline] {
    var result: [Inline] = []
    for child in children(of: parent) {
      appendInlines(of: child, depth: depth, to: &result)
    }
    return result
  }

  private func appendInlines(of node: Node, depth: Int, to result: inout [Inline]) {
    let type = cmark_node_get_type(node)
    let isLeaf = cmark_node_first_child(node) == nil && type != CMARK_NODE_IMAGE
    if depth >= Self.maxDepth && !isLeaf {
      if type == CMARK_NODE_IMAGE {
        result.append(.image(source: string(cmark_node_get_url(node)), alt: textContent(node, keepingImageText: true)))
      } else {
        appendText(textContent(node, keepingImageText: true), to: &result)
      }
      return
    }
    switch type {
    case CMARK_NODE_TEXT:
      appendText(literal(node), to: &result)
    case CMARK_NODE_HTML_INLINE:
      result.append(.html(literal(node)))
    case CMARK_NODE_CODE:
      result.append(.code(literal(node)))
    case CMARK_NODE_SOFTBREAK:
      result.append(.softBreak)
    case CMARK_NODE_LINEBREAK:
      result.append(.lineBreak)
    case CMARK_NODE_EMPH:
      result.append(.emphasis(inlines(in: node, depth: depth + 1)))
    case CMARK_NODE_STRONG:
      result.append(.strong(inlines(in: node, depth: depth + 1)))
    case CMARK_NODE_LINK:
      result.append(.link(destination: string(cmark_node_get_url(node)), children: inlines(in: node, depth: depth + 1)))
    case CMARK_NODE_IMAGE:
      result.append(.image(source: string(cmark_node_get_url(node)), alt: plainText(inlines(in: node, depth: depth + 1))))
    case CMARK_NODE_FOOTNOTE_REFERENCE:
      // cmark rewrites the reference's literal to its footnote number; the label lives on the definition.
      let definition = cmark_node_parent_footnote_def(node)
      result.append(.footnoteReference(literal(definition ?? node)))
    default:
      if typeString(node) == "strikethrough" {
        result.append(.strikethrough(inlines(in: node, depth: depth + 1)))
      } else {
        for child in children(of: node) {
          appendInlines(of: child, depth: depth + 1, to: &result)
        }
      }
    }
  }

  /// Appends text, joined onto a text inline already at the end. cmark splits text at brackets and other
  /// delimiters.
  private func appendText(_ text: String, to result: inout [Inline]) {
    guard !text.isEmpty else { return }
    if case .text(let previous)? = result.last {
      result[result.count - 1] = .text(previous + text)
    } else {
      result.append(.text(text))
    }
  }

  /// The node's text as a browser's `textContent` reads it: text, code and code block contents, with breaks
  /// as spaces, and without raw HTML or image alt text. Blocks are separated by a space. Walks the tree
  /// with cmark's iterator rather than by recursion, so any nesting depth is safe.
  ///
  /// With `keepingImageText`, an image's description is kept, as the text that stands for content nested too deep
  /// to convert.
  private func textContent(_ node: Node, keepingImageText: Bool = false) -> String {
    guard let iterator = cmark_iter_new(node) else { return "" }
    defer { cmark_iter_free(iterator) }
    var text = ""
    var imageDepth = 0
    var needsBlockSeparator = false
    while case let event = cmark_iter_next(iterator), event != CMARK_EVENT_DONE {
      guard let current = cmark_iter_get_node(iterator) else { continue }
      let type = cmark_node_get_type(current)
      if type == CMARK_NODE_IMAGE && !keepingImageText {
        imageDepth += event == CMARK_EVENT_ENTER ? 1 : -1
        continue
      }
      guard imageDepth == 0 else { continue }
      var piece = ""
      switch type {
      case CMARK_NODE_TEXT, CMARK_NODE_CODE:
        piece = literal(current)
      case CMARK_NODE_CODE_BLOCK:
        piece = droppingFinalNewline(literal(current))
        needsBlockSeparator = !text.isEmpty
      case CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK:
        piece = " "
      case CMARK_NODE_PARAGRAPH, CMARK_NODE_HEADING:
        if event == CMARK_EVENT_EXIT { needsBlockSeparator = !text.isEmpty }
      default:
        break
      }
      if !piece.isEmpty {
        if needsBlockSeparator { text += " " }
        needsBlockSeparator = false
        text += piece
      }
    }
    return text
  }

  private func children(of parent: Node) -> [Node] {
    var result: [Node] = []
    var child = cmark_node_first_child(parent)
    while let node = child {
      result.append(node)
      child = cmark_node_next(node)
    }
    return result
  }

  private func literal(_ node: Node) -> String { string(cmark_node_get_literal(node)) }

  private func typeString(_ node: Node) -> String { string(cmark_node_get_type_string(node)) }

  private func string(_ pointer: UnsafePointer<CChar>?) -> String { pointer.map { String(cString: $0) } ?? "" }

  private func droppingFinalNewline(_ text: String) -> String {
    guard let last = text.last, last == "\n" || last == "\r\n" || last == "\r" else { return text }
    return String(text.dropLast())
  }

  /// The text without its final line ending and any blank lines before it. The line range is trimmed the
  /// same way, so an unclosed HTML block's text and lines agree.
  private func droppingTrailingBlankLines(_ text: String) -> String {
    var text = Substring(text)
    while let lineEnd = text.lastIndex(where: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }),
          text[text.index(after: lineEnd)...].allSatisfy({ $0 == " " || $0 == "\t" }) {
      text = text[..<lineEnd]
    }
    return String(text)
  }
}

/// The text an image's alt reads as, without formatting.
private func plainText(_ inlines: [Inline]) -> String {
  inlines.map { inline in
    switch inline {
    case .text(let text), .code(let text), .html(let text): text
    case .softBreak, .lineBreak: " "
    case .emphasis(let children), .strong(let children), .strikethrough(let children), .link(_, let children):
      plainText(children)
    case .image(_, let alt): alt
    case .footnoteReference: ""
    }
  }.joined()
}
