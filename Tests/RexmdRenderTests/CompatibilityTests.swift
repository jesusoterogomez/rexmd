import AppKit
import CoreGraphics
import Darwin
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdRender
import RexmdTerminal
import Testing
import cmark_gfm
import cmark_gfm_extensions

/// The compatibility corpus: every Markdown file in `Tests/Fixtures/compat`, each about one area of Markdown, and
/// documents made here because they are too large or too hostile to keep as files (10 MB on one line, 10,000-item
/// lists, a thousand levels of nesting, CR line endings, invalid UTF-8, NUL bytes).
///
/// Each one is parsed, built and laid out whole, as a preview and as raw source, and drawn through `TileRasterizer` as
/// the reference-image tests draw (its first tiles and its last), within a time and memory budget. Then the page is
/// checked for what a reader would call broken:
///
/// - **Lost text:** every word of cmark's own plain-text reading of the document shows on the page (in its text, a
///   table's cells or an image's alt text), and so does every word of an HTML block's text and of an image tag's alt
///   text, unless the case lists it as dropped on purpose.
/// - **Raw markers:** no `**`, `~~`, `](` and the like in the page's proportional text, where they mean Markdown that
///   was not read. Code, raw HTML and front matter, drawn monospaced, are left out.
/// - **Overlaps:** no line overlaps the one before it, and no wrapping line runs past the column's edges.
///
/// Set `REXMD_COMPAT_OUT` to a folder to keep each case's drawn tiles there as PNGs, for a look; nothing is written
/// otherwise. Set `REXMD_COMPAT_DIR` to a folder of more Markdown files, such as READMEs fetched for a check, to run
/// them as cases too. A crash or a hang stops the run, so run it under a timeout to find one.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct CompatibilityTests {
  @Test(arguments: CompatCase.all)
  func rendersWithinBudget(_ compat: CompatCase) throws {
    let report = try CompatRun.run(compat)
    for problem in report.problems { Issue.record("\(compat.name): \(problem)") }
  }
}

// MARK: - Cases

/// `Tests/Fixtures/compat`.
let compatDirectory = fixturesDirectory.appendingPathComponent("compat")

/// One document of the corpus and what is allowed for it.
struct CompatCase: Sendable, CustomTestStringConvertible {
  var name: String
  /// The document's bytes, made when the case runs so a large one is not held between runs.
  var bytes: @Sendable () -> Data
  /// Where its images are looked for.
  var baseDirectory: URL = compatDirectory
  /// The time to parse, build, lay out and draw it as a preview and as raw source.
  var budget: Duration = .seconds(2)
  /// How much the process's memory footprint may grow while the case runs, in MB.
  var memoryBudgetMB: Double = 150
  /// Words of cmark's plain text the page may leave out, each for a reason given where the case is made.
  var droppedWords: Set<String> = []
  /// Markers that may show in proportional text, as in a document that writes them escaped.
  var allowedMarkers: Set<String> = []

  var testDescription: String { name }

  static var all: [CompatCase] { files(in: compatDirectory, expectations: fixtureExpectations) + generated + extra }

  /// Every `.md` file in `directory`, sorted, with what `expectations` allows for it by file name.
  static func files(in directory: URL, expectations: [String: CompatCase] = [:]) -> [CompatCase] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.filter { $0.hasSuffix(".md") }.sorted().map { name in
      var compat = expectations[name] ?? CompatCase(name: name, bytes: { Data() })
      let url = directory.appendingPathComponent(name)
      compat.name = name
      compat.baseDirectory = directory
      compat.bytes = { (try? Data(contentsOf: url)) ?? Data() }
      return compat
    }
  }

  /// The files in `REXMD_COMPAT_DIR`, with a larger budget, as real documents can be long.
  static var extra: [CompatCase] {
    guard let path = ProcessInfo.processInfo.environment["REXMD_COMPAT_DIR"] else { return [] }
    return files(in: URL(fileURLWithPath: path)).map { compat in
      var compat = compat
      compat.budget = .seconds(5)
      compat.memoryBudgetMB = 300
      return compat
    }
  }

  /// What the corpus files may do, by file name.
  static let fixtureExpectations: [String: CompatCase] = {
    func allowing(markers: Set<String> = [], dropping words: Set<String> = []) -> CompatCase {
      CompatCase(name: "", bytes: { Data() }, droppedWords: words, allowedMarkers: markers)
    }
    return [
      // Unbalanced and spaced delimiters are text in CommonMark.
      "emphasis.md": allowing(markers: ["**"]),
      // `~~~three~~~` is not strikethrough, and an unknown alert kind and a reference without a definition stay text.
      "gfm-misc.md": allowing(markers: ["~~", "~~~", "[!", "[^"]),
      // Front matter comments are not shown.
      "front-matter-yaml.md": allowing(dropping: ["comment"]),
    ]
  }()

  /// Documents made in code.
  static var generated: [CompatCase] {
    func text(
      _ name: String, budget: Duration = .seconds(2), memoryMB: Double = 150, markers: Set<String> = [],
      _ make: @escaping @Sendable () -> String
    ) -> CompatCase {
      CompatCase(
        name: name, bytes: { Data(make().utf8) }, budget: budget, memoryBudgetMB: memoryMB, allowedMarkers: markers)
    }
    func raw(_ name: String, _ make: @escaping @Sendable () -> [UInt8]) -> CompatCase {
      CompatCase(name: name, bytes: { Data(make()) })
    }
    let blocks: @Sendable () -> String = {
      (try? String(contentsOf: compatDirectory.appendingPathComponent("commonmark-blocks.md"), encoding: .utf8)) ?? ""
    }
    return [
      // Line endings and encodings.
      text("generated-crlf") { blocks().replacingOccurrences(of: "\n", with: "\r\n") },
      text("generated-cr-only") { blocks().replacingOccurrences(of: "\n", with: "\r") },
      raw("generated-bom") { [0xEF, 0xBB, 0xBF] + Array("# Title after a BOM\n\nText.\n".utf8) },
      raw("generated-bom-front-matter") { [0xEF, 0xBB, 0xBF] + Array("---\ntitle: After a BOM\n---\n\n# Heading\n".utf8) },
      raw("generated-latin1") { Array("# Caf".utf8) + [0xE9] + Array("\n\nCr".utf8) + [0xE8] + Array("me br".utf8) + [0xFB, 0x6C, 0xE9, 0x65, 0x0A] },
      raw("generated-invalid-utf8") {
        Array("Bad bytes: ".utf8) + [0xC3, 0x28, 0x20, 0xA0, 0xA1, 0x20, 0xE2, 0x28, 0xA1, 0x20, 0xF0, 0x90, 0x28, 0xBC, 0x20, 0xFF, 0xFE]
          + Array(" end\n\n```\ncode ".utf8) + [0xC0, 0xAF] + Array("\n```\n".utf8)
      },
      raw("generated-nul-bytes") {
        Array("before".utf8) + [0] + Array("after\n\n# Head".utf8) + [0] + Array("ing\n\n```\ncode".utf8) + [0]
          + Array("nul\n```\n\n| a | b |\n|---|---|\n| x".utf8) + [0] + Array(" | y |\n".utf8)
      },
      text("generated-tabs") {
        "\tcode by tab\n\n-\titem by tab\n\n>\tquote by tab\n\n| a\t| b |\n|---|---|\n|\tx | y\t|\n\ntext\twith\ttabs\n\n```\n\tindented\n\t\tmore\n```\n"
      },
      text("generated-control-characters") {
        "Bell \u{07} escape \u{1B}[31m backspace \u{08} form feed \u{0C} vertical tab \u{0B} DEL \u{7F} C1 \u{85}\u{9B} end.\n"
      },
      // Size.
      text("generated-10mb-line", budget: .seconds(20), memoryMB: 1_500) {
        String(repeating: "lorem ipsum dolor sit amet ", count: 10_000_000 / 27)
      },
      text("generated-10mb-unbroken-line", budget: .seconds(20), memoryMB: 1_500) {
        String(repeating: "x", count: 10_000_000)
      },
      text("generated-10k-items", budget: .seconds(5), memoryMB: 400) {
        (1...10_000).map { "- item \($0)\n" }.joined()
      },
      text("generated-10k-ordered", budget: .seconds(5), memoryMB: 400) {
        (1...10_000).map { "\($0). item\n" }.joined()
      },
      text("generated-10k-tasks", budget: .seconds(5), memoryMB: 400) {
        (1...10_000).map { "- [\($0 % 2 == 0 ? "x" : " ")] task \($0)\n" }.joined()
      },
      text("generated-5k-headings", budget: .seconds(5), memoryMB: 400) {
        (1...5_000).map { "\(String(repeating: "#", count: $0 % 6 + 1)) Heading \($0)\n\nText \($0).\n\n" }.joined()
      },
      text("generated-5k-row-table", budget: .seconds(5), memoryMB: 400) {
        "| n | name | value |\n|---:|---|---|\n" + (1...5_000).map { "| \($0) | row \($0) | `v\($0)` |\n" }.joined()
      },
      text("generated-200-column-table", budget: .seconds(5)) {
        let columns = 0..<200
        return "|" + columns.map { " h\($0) |" }.joined() + "\n|" + columns.map { _ in "---|" }.joined() + "\n|"
          + columns.map { " c\($0) |" }.joined() + "\n"
      },
      text("generated-100k-line-code-block", budget: .seconds(10), memoryMB: 600) {
        "```swift\n" + (1...100_000).map { "let value\($0) = \($0) // line\n" }.joined() + "```\n"
      },
      text("generated-2k-footnotes", budget: .seconds(5), memoryMB: 400) {
        (1...2_000).map { "Text[^n\($0)].\n\n" }.joined() + (1...2_000).map { "[^n\($0)]: Note \($0).\n" }.joined()
      },
      text("generated-5k-html-lines", budget: .seconds(5), memoryMB: 400) {
        "<div>\n" + (1...5_000).map { "<p>para \($0)</p>\n" }.joined() + "</div>\n"
      },
      text("generated-huge-mermaid-source", budget: .seconds(5)) {
        "```mermaid\nflowchart TD\n" + (1...3_000).map { "  n\($0) --> n\($0 + 1)\n" }.joined() + "```\n"
      },
      // Pathological nesting.
      text("generated-1000-quotes") { String(repeating: "> ", count: 1_000) + "deep quote\n" },
      text("generated-1000-quote-lines") { (1...1_000).map { String(repeating: ">", count: $0) + " level \($0)\n" }.joined() },
      text("generated-1000-bullets") { String(repeating: "* ", count: 1_000) + "deep bullet\n" },
      text("generated-1000-ordered") { String(repeating: "1. ", count: 1_000) + "deep number\n" },
      text("generated-200-indented-levels", budget: .seconds(5)) {
        (0..<200).map { String(repeating: "  ", count: $0) + "- level \($0)\n" }.joined()
      },
      text("generated-1000-emphasis") { String(repeating: "*", count: 1_000) + "word" + String(repeating: "*", count: 1_000) + "\n" },
      text("generated-nested-emphasis") {
        (0..<500).map { $0 % 2 == 0 ? "*a " : "**b " }.joined() + "core"
          + (0..<500).reversed().map { $0 % 2 == 0 ? " a*" : " b**" }.joined() + "\n"
      },
      text("generated-10k-brackets") { String(repeating: "[", count: 10_000) + "x" + String(repeating: "]", count: 10_000) + "\n" },
      // An unclosed destination leaves the brackets and parentheses as text.
      text("generated-nested-links", markers: ["]("]) { String(repeating: "[a](", count: 2_000) + "x" + String(repeating: ")", count: 2_000) + "\n" },
      text("generated-nested-images") { String(repeating: "![", count: 2_000) + "x" + String(repeating: "](i.png)", count: 2_000) + "\n" },
      text("generated-10k-backticks") { String(repeating: "`", count: 10_000) + "\n" },
      text("generated-unclosed-everything", markers: ["**", "](", "~~"]) {
        "**bold *em ~~strike `code [link](http://x <b> <!-- \n\n```\n" + String(repeating: "* [", count: 2_000) + "\n"
      },
      text("generated-5k-link-references", budget: .seconds(5)) {
        (1...5_000).map { "[l\($0)]\n" }.joined() + "\n" + (1...5_000).map { "[l\($0)]: https://example.com/\($0)\n" }.joined()
      },
      text("generated-1000-nested-html-inline") {
        String(repeating: "<span>", count: 1_000) + "deep" + String(repeating: "</span>", count: 1_000) + "\n"
      },
      // Only the quote's first marker makes it an alert; the others are its text, as on GitHub.
      text("generated-1000-blockquote-alerts", markers: ["[!"]) { String(repeating: "> [!NOTE]\n", count: 1_000) + "> body\n" },
    ]
  }
}

// MARK: - Running a case

/// Timings and problems from running one case.
@MainActor struct CompatRun {
  var problems: [String] = []

  static func run(_ compat: CompatCase) throws -> CompatRun {
    var report = CompatRun()
    let data = compat.bytes()
    let memoryBefore = footprintMB()
    let clock = ContinuousClock()
    let started = clock.now
    let widthPx = 1200
    let document = parseMarkdown(data)
    let parsed = clock.now
    let preview = Page(
      preview: document, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: widthPx, scale: 2, zoom: 1),
      images: FileImageProvider(baseDirectory: compat.baseDirectory), highlights: HighlightStore())
    preview.ensureLayout(throughY: .infinity)
    let laidOut = clock.now
    let previewTiles = drawTiles(preview, widthPx: widthPx, name: compat.name, view: "preview")
    let drawn = clock.now
    let raw = Page(raw: document, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: widthPx, scale: 2, zoom: 1))
    raw.ensureLayout(throughY: .infinity)
    _ = drawTiles(raw, widthPx: widthPx, name: compat.name, view: "raw")
    let finished = clock.now
    let memoryGrowth = footprintMB() - memoryBefore

    let elapsed = finished - started, budget = timingLimit(compat.budget)
    if elapsed > budget {
      report.problems.append(
        "took \(milliseconds(elapsed)) ms, over its \(milliseconds(budget)) ms budget (parse \(milliseconds(parsed - started)), "
          + "preview layout \(milliseconds(laidOut - parsed)), draw \(milliseconds(drawn - laidOut)), raw \(milliseconds(finished - drawn)))")
    }
    if memoryGrowth > compat.memoryBudgetMB {
      report.problems.append("memory grew \(Int(memoryGrowth)) MB, over its \(Int(compat.memoryBudgetMB)) MB budget")
    }
    if preview.heightPx <= 0 || previewTiles == 0 { report.problems.append("the preview has no height") }

    let shown = shownWords(preview)
    let missing = plainTextWords(data).union(htmlTextWords(data)).subtracting(shown).subtracting(compat.droppedWords)
    if !missing.isEmpty {
      report.problems.append("lost text: \(missing.sorted().prefix(20).joined(separator: " "))")
    }
    let markers = rawMarkers(in: preview).subtracting(compat.allowedMarkers)
    if !markers.isEmpty { report.problems.append("raw markers in proportional text: \(markers.sorted())") }
    report.problems += overlaps(in: preview)
    if ProcessInfo.processInfo.environment["REXMD_COMPAT_TIMES"] == "1" {
      print(
        "compat \(compat.name): \(milliseconds(elapsed)) ms, \(Int(memoryGrowth)) MB, \(preview.heightPx) px, "
          + "\(preview.storage.length) characters, \(tagsShown(in: preview)) HTML tags shown as source")
    }
    return report
  }

  /// Draws every tile of `page`, or for a long page its first three and its last, returning how many tiles it has, and
  /// writes them to `REXMD_COMPAT_OUT` when that is set.
  private static func drawTiles(_ page: Page, widthPx: Int, name: String, view: String) -> Int {
    let count = (page.heightPx + TileRasterizer.tileHeightPx - 1) / TileRasterizer.tileHeightPx
    let output = ProcessInfo.processInfo.environment["REXMD_COMPAT_OUT"].map { URL(fileURLWithPath: $0) }
    let indices = count <= 12 ? Array(0..<count) : [0, 1, 2, count - 1]
    for index in indices {
      let pixels = tile(page, index, widthPx: widthPx)
      if let output {
        try? writePNG(pixels, to: output.appendingPathComponent("\(name)-\(view)-\(index).png"))
      }
    }
    return count
  }

  private static func milliseconds(_ duration: Duration) -> Int {
    Int(Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15)
  }
}

// MARK: - Checks

/// The words of the page's text, its tables' cells and its images' alt text, in lower case. A word is a run of letters
/// and digits; a footnote number raised off the baseline is a word of its own.
@MainActor func shownWords(_ page: Page) -> Set<String> {
  var texts: [String] = []
  let all = NSRange(location: 0, length: page.storage.length)
  page.storage.enumerateAttribute(.baselineOffset, in: all) { _, range, _ in
    texts.append(page.storage.attributedSubstring(from: range).string)
  }
  page.storage.enumerateAttribute(.attachment, in: all) { value, _, _ in
    switch (value as? NSTextAttachment)?.attachmentCell {
    case let table as TableAttachmentCell: texts += table.cells.joined().map(\.string)
    case let image as ImageAttachmentCell: texts.append(image.alt.string)
    default: break
    }
  }
  var words = Set<String>()
  for text in texts { words.formUnion(compatWords(in: text)) }
  return words
}

/// The words, in lower case, of the text cmark-gfm reads in `data` with the extensions rexmd uses: what a reader of the
/// document expects to see, read independently of rexmd's block model. Text, code and image descriptions count; raw
/// HTML, breaks, footnote references and block edges separate words.
func plainTextWords(_ data: Data) -> Set<String> {
  cmark_gfm_core_extensions_ensure_registered()
  guard let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES) else { return [] }
  defer { cmark_parser_free(parser) }
  for name in ["table", "strikethrough", "tasklist", "autolink"] {
    if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
  }
  data.withUnsafeBytes { bytes in
    cmark_parser_feed(parser, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count)
  }
  guard let root = cmark_parser_finish(parser), let iterator = cmark_iter_new(root) else { return [] }
  defer {
    cmark_iter_free(iterator)
    cmark_node_free(root)
  }
  var text = ""
  while case let event = cmark_iter_next(iterator), event != CMARK_EVENT_DONE {
    guard let node = cmark_iter_get_node(iterator) else { continue }
    switch cmark_node_get_type(node) {
    case CMARK_NODE_TEXT, CMARK_NODE_CODE, CMARK_NODE_CODE_BLOCK:
      text += cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
    case CMARK_NODE_EMPH, CMARK_NODE_STRONG, CMARK_NODE_LINK, CMARK_NODE_IMAGE:
      continue
    default:
      if cmark_node_get_type_string(node).map({ String(cString: $0) }) == "strikethrough" { continue }
      text += " "
    }
  }
  return compatWords(in: text)
}

/// The words, in lower case, that raw HTML holds as content, as a browser shows it: an HTML block's text outside its
/// tags and comments, and the `alt` text of every image tag, in a block or in a paragraph. Attribute values other than
/// `alt`, comments and entities (`&nbsp;`, `&#160;`) are not words; a tag shown as source shows them anyway.
func htmlTextWords(_ data: Data) -> Set<String> {
  cmark_gfm_core_extensions_ensure_registered()
  guard let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES) else { return [] }
  defer { cmark_parser_free(parser) }
  for name in ["table", "strikethrough", "tasklist", "autolink"] {
    if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
  }
  data.withUnsafeBytes { bytes in
    cmark_parser_feed(parser, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count)
  }
  guard let root = cmark_parser_finish(parser), let iterator = cmark_iter_new(root) else { return [] }
  defer {
    cmark_iter_free(iterator)
    cmark_node_free(root)
  }
  func replacing(_ pattern: String, in text: String, with template: String = " ") -> String {
    let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    return regex.stringByReplacingMatches(
      in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
  }
  func alts(in html: String) -> String {
    let regex = try! NSRegularExpression(pattern: #"\salt\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: [.caseInsensitive])
    let text = html as NSString
    return regex.matches(in: html, range: NSRange(location: 0, length: text.length)).map { match in
      (1...2).compactMap { match.range(at: $0).location == NSNotFound ? nil : text.substring(with: match.range(at: $0)) }
        .joined()
    }.joined(separator: " ")
  }
  var text = ""
  while case let event = cmark_iter_next(iterator), event != CMARK_EVENT_DONE {
    guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) else { continue }
    let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
    switch cmark_node_get_type(node) {
    case CMARK_NODE_HTML_BLOCK:
      let uncommented = replacing(#"<!--[\s\S]*?-->"#, in: literal)
      text += " " + alts(in: uncommented) + " " + replacing(#"&#?[a-z0-9]+;"#, in: replacing(#"<[^>]*>"#, in: uncommented))
    case CMARK_NODE_HTML_INLINE where !literal.hasPrefix("<!--"):
      text += " " + alts(in: literal)
    default:
      break
    }
  }
  return compatWords(in: text)
}

/// How many HTML tags and comments the page shows as written, in its text.
@MainActor func tagsShown(in page: Page) -> Int {
  let regex = try! NSRegularExpression(pattern: #"</?[A-Za-z][A-Za-z0-9-]*[\s/>]|<!--"#)
  return regex.numberOfMatches(in: page.storage.string, range: NSRange(location: 0, length: page.storage.length))
}

/// Runs of letters and digits in `text`, in lower case.
func compatWords(in text: String) -> Set<String> {
  var words = Set<String>(), word = ""
  for character in text {
    if character.isLetter || character.isNumber {
      word.append(character)
    } else if !word.isEmpty {
      words.insert(word.lowercased())
      word = ""
    }
  }
  if !word.isEmpty { words.insert(word.lowercased()) }
  return words
}

/// Markdown markers left in the page's proportional text: text not drawn in a monospaced font, so not code, raw
/// HTML or front matter.
@MainActor func rawMarkers(in page: Page) -> Set<String> {
  let markers = ["**", "__", "~~", "](", "![", "[^", "[!", "```", "~~~"]
  var found = Set<String>()
  let text = page.storage.string as NSString
  page.storage.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
    guard let font = value as? NSFont, !font.isFixedPitch else { return }
    let run = text.substring(with: range)
    for marker in markers where run.contains(marker) { found.insert(marker) }
  }
  return found
}

/// Lines that overlap the line above them, or wrapping lines that run past the column's edges.
@MainActor func overlaps(in page: Page) -> [String] {
  let layoutManager = page.layoutManager
  let width = page.container.size.width
  let glyphs = layoutManager.glyphRange(for: page.container)
  var problems: [String] = []
  var previousBottom = -CGFloat.infinity
  layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, glyphRange, stop in
    let character = layoutManager.characterIndexForGlyph(at: glyphRange.location)
    let style = page.storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
    if rect.minY < previousBottom - 0.5 {
      problems.append("the line at character \(character) starts \(previousBottom - rect.minY) px above the end of the one before it")
    }
    previousBottom = rect.maxY
    let wraps = style?.lineBreakMode != .byClipping
    if wraps && (used.maxX > width + 0.5 || used.minX < -0.5) && used.width > 0 {
      problems.append("the line at character \(character) runs from x \(Int(used.minX)) to \(Int(used.maxX)), outside the column 0 to \(Int(width))")
    }
    // Indents leave a wrapping paragraph a quarter of the column at least, or its text is a letter or two a line.
    if wraps, let style, max(style.headIndent, style.firstLineHeadIndent) - min(style.tailIndent, 0) > width * 0.75 {
      problems.append("the line at character \(character) is indented to x \(Int(style.headIndent)) of a column \(Int(width)) wide")
    }
    if problems.count >= 5 { stop.pointee = true }
  }
  return problems
}

/// The process's memory footprint in MB, as Activity Monitor counts it.
func footprintMB() -> Double {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
  let result = withUnsafeMutablePointer(to: &info) { pointer in
    pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}
