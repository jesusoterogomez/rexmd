import Foundation
import Testing
import RexmdDocument

@Suite struct MarkdownParserTests {
  @Test func sampleCoversEveryConstruct() throws {
    let doc = parseMarkdown(try Data(contentsOf: fixture("sample.md")))
    let kinds = doc.blocks.map { String(describing: $0.kind).prefix { $0 != "(" } }
    for expected in ["frontMatter", "heading", "paragraph", "list", "blockQuote", "alert", "codeBlock", "table", "thematicBreak", "footnoteDefinition"] {
      #expect(kinds.contains { $0 == expected }, "missing \(expected)")
    }
  }

  @Test func lineRangesCountFromFileTop() {
    let doc = parseMarkdown(Data("---\ntitle: x\n---\n\n# One\n\ntext\n".utf8))
    #expect(doc.blocks[0].lines == LineRange(start: 1, end: 3))
    #expect(doc.blocks[1].kind == .heading(level: 1, content: [.text("One")], slug: "one"))
    #expect(doc.blocks[1].lines == LineRange(start: 5, end: 5))
  }

  @Test func alertAndTaskList() {
    let doc = parseMarkdown(Data("> [!WARNING]\n> careful\n\n- [x] done\n- [ ] todo\n".utf8))
    guard case .alert(.warning, _) = doc.blocks[0].kind else { Issue.record("not an alert"); return }
    guard case .list(false, _, let items) = doc.blocks[1].kind else { Issue.record("not a list"); return }
    #expect(items.map(\.checked) == [true, false])
  }

  @Test func duplicateHeadingSlugs() {
    let doc = parseMarkdown(Data("# A b\n\n# A b\n".utf8))
    #expect(doc.blocks.compactMap { if case .heading(_, _, let s) = $0.kind { s } else { nil } } == ["a-b", "a-b-1"])
  }

  @Test func degenerateSources() {
    #expect(parseMarkdown(Data()).blocks.isEmpty)
    #expect(parseMarkdown(Data("---\na: b\n---".utf8)).blocks.count == 1)
    #expect(parseMarkdown(Data("no newline".utf8)).blocks.count == 1)
    #expect(parseMarkdown(Data([0x61, 0xff, 0x62])).source == "a\u{fffd}b")
  }

  @Test func frontMatterEntriesAndNestedLines() {
    let doc = parseMarkdown(Data("---\na: 1\nb: c: d\n---\n- x\n\n  > quoted\n".utf8))
    #expect(doc.blocks[0].kind == .frontMatter([.init(key: "a", value: "1"), .init(key: "b", value: "c: d")]))
    #expect(doc.lineCount == 7)
    guard case .list(_, _, let items) = doc.blocks[1].kind else { Issue.record("not a list"); return }
    #expect(items[0].blocks[1].lines == LineRange(start: 7, end: 7))
    // Without a closing `---` the text is plain Markdown: a rule, then a paragraph.
    #expect(parseMarkdown(Data("---\na: b\n".utf8)).blocks.map(\.kind) == [.thematicBreak, .paragraph([.text("a: b")])])
  }

  @Test func rangesEndOnTheBlocksLastLine() {
    let doc = parseMarkdown(Data("- a\n- b\n\n---\n\ntext\n".utf8))
    #expect(doc.blocks.map(\.lines) == [LineRange(start: 1, end: 2), LineRange(start: 4, end: 4), LineRange(start: 6, end: 6)])
  }

  @Test func tableCellsAndAlignments() {
    let doc = parseMarkdown(Data("| a | b | c |\n| --- | :-: | --: |\n| 1 | 2 | 3 |\n".utf8))
    guard case .table(let table) = doc.blocks[0].kind else { Issue.record("not a table"); return }
    #expect(table.alignments == [.left, .center, .right])
    #expect(table.header == [[.text("a")], [.text("b")], [.text("c")]])
    #expect(table.rows == [[[.text("1")], [.text("2")], [.text("3")]]])
  }

  @Test func paragraphRunningIntoTable() {
    let table = "| a | b |\n| - | - |\n| 1 | 2 |\n"
    #expect(parseMarkdown(Data("intro text\n\(table)".utf8)).blocks.map(\.lines)
      == [LineRange(start: 1, end: 1), LineRange(start: 2, end: 4)])
    #expect(parseMarkdown(Data("---\na: b\n---\nintro text\n\(table)".utf8)).blocks.map(\.lines)
      == [LineRange(start: 1, end: 3), LineRange(start: 4, end: 4), LineRange(start: 5, end: 7)])
    #expect(parseMarkdown(Data("one\ntwo\n| a | b |\n| - | - |\n".utf8)).blocks.map(\.lines)
      == [LineRange(start: 1, end: 2), LineRange(start: 3, end: 4)])
  }

  @Test func frontMatterNeedsKeyValueLines() {
    let doc = parseMarkdown(Data("---\n\n# Title\n\nBody\n\n---\n\nMore\n".utf8))
    #expect(doc.blocks.count == 5)
    #expect(doc.blocks.first?.kind == .thematicBreak)
    #expect(parseMarkdown(Data("---\n---\n".utf8)).blocks.map(\.kind) == [.thematicBreak, .thematicBreak])
  }

  @Test func frontMatterContinuationLines() {
    let doc = parseMarkdown(Data("---\n# comment\ntags:\n  - a\n  - b\nauthors:\n- c\ntitle: x\nsummary: one\n  two\n---\n".utf8))
    #expect(doc.blocks.map(\.kind) == [.frontMatter([
      .init(key: "tags", value: "a, b"), .init(key: "authors", value: "c"),
      .init(key: "title", value: "x"), .init(key: "summary", value: "one two"),
    ])])
  }

  @Test func deepQuoteNestingIsCapped() {
    let doc = parseMarkdown(Data((String(repeating: ">", count: 100_000) + " x\n").utf8))
    #expect(doc.blocks.count == 1)
    var block = doc.blocks[0]
    var depth = 0
    while case .blockQuote(let children) = block.kind, let first = children.first {
      block = first
      depth += 1
    }
    #expect(depth == 64)
    #expect(block.kind == .paragraph([.text("x")]))
  }

  @Test func deepEmphasisNestingIsCapped() {
    let n = 10_000
    let doc = parseMarkdown(Data((String(repeating: "*a ", count: n) + "b" + String(repeating: "* c", count: n) + "\n").utf8))
    guard case .paragraph(var inlines) = doc.blocks.first?.kind else { Issue.record("not a paragraph"); return }
    var depth = 0
    while let nested = inlines.lazy.compactMap({ if case .emphasis(let children) = $0 { children } else { nil } }).first {
      inlines = nested
      depth += 1
    }
    #expect(depth == 64)
    #expect(inlines.contains { if case .text(let text) = $0 { text.contains("b") } else { false } })
  }

  @Test func unclosedHTMLBlockTextMatchesRange() {
    let doc = parseMarkdown(Data("<!--\nx\n\n\n".utf8))
    #expect(doc.blocks.map(\.kind) == [.html("<!--\nx")])
    #expect(doc.blocks.map(\.lines) == [LineRange(start: 1, end: 2)])
  }

  @Test func byteOrderMarkIsDropped() {
    let doc = parseMarkdown(Data("\u{FEFF}---\na: b\n---\n".utf8))
    #expect(doc.source == "---\na: b\n---\n")
    #expect(doc.blocks.map(\.kind) == [.frontMatter([.init(key: "a", value: "b")])])
  }

  @Test func alertBodyStartsAfterMarkerLine() {
    let doc = parseMarkdown(Data("> [!NOTE]\n> body\n".utf8))
    guard case .alert(.note, let blocks) = doc.blocks.first?.kind else { Issue.record("not an alert"); return }
    #expect(blocks.map(\.lines) == [LineRange(start: 2, end: 2)])
  }

  /// Each inline tag is an `.html` inline of its own; text that only spells a tag stays text.
  @Test func inlineHTMLIsKeptApartFromText() {
    let doc = parseMarkdown(Data("a<br>b <kbd>C</kbd> \\<br> &lt;i&gt;\n".utf8))
    #expect(
      doc.blocks.first?.kind
        == .paragraph([.text("a"), .html("<br>"), .text("b "), .html("<kbd>"), .text("C"), .html("</kbd>"),
          .text(" <br> <i>")]))
  }

  @Test func inlineHTMLIsLeftOutOfSlugs() {
    let doc = parseMarkdown(Data("# Hi <em>x</em>\n".utf8))
    guard case .heading(_, _, let slug) = doc.blocks.first?.kind else { Issue.record("not a heading"); return }
    #expect(slug == "hi-x")
  }
}
