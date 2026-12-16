import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// Parses Markdown into blocks. The bytes are decoded as UTF-8, with invalid bytes replaced by U+FFFD.
public func parseMarkdown(_ data: Data) -> Document {
  let source = String(decoding: data, as: UTF8.self)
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
private struct CmarkConverter {
  /// Lines removed above the body (the front matter), added to every line cmark reports.
  let lineOffset: Int
  /// `blankLines[n - 1]` tells whether line `n` of the whole source is blank.
  let blankLines: [Bool]
  var slugger = Slugger()

  mutating func parse(_ body: Substring) -> [Block] {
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
    return blocks(in: root)
  }

  private mutating func blocks(in parent: Node) -> [Block] {
    children(of: parent).compactMap { block($0) }
  }

  private mutating func block(_ node: Node) -> Block? {
    let kind: Block.Kind
    switch cmark_node_get_type(node) {
    case CMARK_NODE_PARAGRAPH:
      kind = .paragraph(inlines(in: node))
    case CMARK_NODE_HEADING:
      let content = inlines(in: node)
      kind = .heading(level: Int(cmark_node_get_heading_level(node)), content: content, slug: slugger.slug(plainText(content)))
    case CMARK_NODE_CODE_BLOCK:
      let language = string(cmark_node_get_fence_info(node)).split(whereSeparator: \.isWhitespace).first.map(String.init)
      kind = .codeBlock(language: language, text: droppingFinalNewline(literal(node)))
    case CMARK_NODE_HTML_BLOCK:
      kind = .html(droppingFinalNewline(literal(node)))
    case CMARK_NODE_BLOCK_QUOTE:
      kind = quoteOrAlert(blocks(in: node))
    case CMARK_NODE_LIST:
      let ordered = cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
      let items = children(of: node).map { item in
        ListItem(
          checked: typeString(item) == "tasklist" ? cmark_gfm_extensions_get_tasklist_item_checked(item) : nil,
          blocks: blocks(in: item)
        )
      }
      kind = .list(ordered: ordered, start: ordered ? Int(cmark_node_get_list_start(node)) : 1, items: items)
    case CMARK_NODE_THEMATIC_BREAK:
      kind = .thematicBreak
    case CMARK_NODE_FOOTNOTE_DEFINITION:
      kind = .footnoteDefinition(label: literal(node), blocks: blocks(in: node))
    default:
      guard typeString(node) == "table" else { return nil }
      kind = .table(table(node))
    }
    return Block(kind: kind, lines: lineRange(node))
  }

  /// The node's lines counted from the top of the file. cmark ends a block that a later line closes (a list,
  /// a rule) on the line before that one, so blank lines in between are trimmed off. A fenced code block is
  /// kept whole: when its fence is never closed, trailing blank lines are part of its text.
  private func lineRange(_ node: Node) -> LineRange {
    let start = Int(cmark_node_get_start_line(node)) + lineOffset
    var end = Int(cmark_node_get_end_line(node)) + lineOffset
    var fenceLength: Int32 = 0, fenceOffset: Int32 = 0, fenceCharacter: CChar = 0
    let isFencedCode = cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK
      && cmark_node_get_fenced(node, &fenceLength, &fenceOffset, &fenceCharacter) != 0
    if !isFencedCode {
      while end > start, end <= blankLines.count, blankLines[end - 1] { end -= 1 }
    }
    return LineRange(start: start, end: end)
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
    if rest.isEmpty {
      content.removeFirst()
      if content.first == .softBreak || content.first == .lineBreak { content.removeFirst() }
    } else {
      content[0] = .text(String(rest))
    }
    var blocks = children
    if content.isEmpty {
      blocks.removeFirst()
    } else {
      blocks[0].kind = .paragraph(content)
    }
    return .alert(alertKind, blocks)
  }

  private func table(_ node: Node) -> TableData {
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
      let cells = children(of: row).map { inlines(in: $0) }
      if cmark_gfm_extensions_get_table_row_is_header(row) != 0 {
        header = cells
      } else {
        rows.append(cells)
      }
    }
    return TableData(header: header, rows: rows, alignments: alignments)
  }

  private func inlines(in parent: Node) -> [Inline] {
    var result: [Inline] = []
    for child in children(of: parent) {
      appendInlines(of: child, to: &result)
    }
    return result
  }

  private func appendInlines(of node: Node, to result: inout [Inline]) {
    switch cmark_node_get_type(node) {
    case CMARK_NODE_TEXT, CMARK_NODE_HTML_INLINE:
      // cmark splits text at brackets and other delimiters; adjacent pieces are joined again.
      if case .text(let previous)? = result.last {
        result[result.count - 1] = .text(previous + literal(node))
      } else {
        result.append(.text(literal(node)))
      }
    case CMARK_NODE_CODE:
      result.append(.code(literal(node)))
    case CMARK_NODE_SOFTBREAK:
      result.append(.softBreak)
    case CMARK_NODE_LINEBREAK:
      result.append(.lineBreak)
    case CMARK_NODE_EMPH:
      result.append(.emphasis(inlines(in: node)))
    case CMARK_NODE_STRONG:
      result.append(.strong(inlines(in: node)))
    case CMARK_NODE_LINK:
      result.append(.link(destination: string(cmark_node_get_url(node)), children: inlines(in: node)))
    case CMARK_NODE_IMAGE:
      result.append(.image(source: string(cmark_node_get_url(node)), alt: plainText(inlines(in: node))))
    case CMARK_NODE_FOOTNOTE_REFERENCE:
      // cmark rewrites the reference's literal to its footnote number; the label lives on the definition.
      let definition = cmark_node_parent_footnote_def(node)
      result.append(.footnoteReference(literal(definition ?? node)))
    default:
      if typeString(node) == "strikethrough" {
        result.append(.strikethrough(inlines(in: node)))
      } else {
        for child in children(of: node) {
          appendInlines(of: child, to: &result)
        }
      }
    }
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
    text.hasSuffix("\n") ? String(text.dropLast()) : text
  }
}

/// The text a heading or image alt reads as, without formatting.
private func plainText(_ inlines: [Inline]) -> String {
  inlines.map { inline in
    switch inline {
    case .text(let text), .code(let text): text
    case .softBreak, .lineBreak: " "
    case .emphasis(let children), .strong(let children), .strikethrough(let children), .link(_, let children):
      plainText(children)
    case .image(_, let alt): alt
    case .footnoteReference: ""
    }
  }.joined()
}
