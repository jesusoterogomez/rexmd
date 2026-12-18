import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// Layout cases found by the compatibility corpus (`Tests/Fixtures/compat`).
@MainActor @Suite struct CompatLayoutTests {
  private let typography = Typography(metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))

  /// The paragraph style of the paragraph holding the first `needle` in `text`.
  private func paragraphStyle(of needle: String, in text: NSAttributedString) -> NSParagraphStyle? {
    let location = (text.string as NSString).range(of: needle).location
    guard location != NSNotFound else { return nil }
    return text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
  }

  /// The laid-out bounds of the first `needle` on `page`, from the left of the text column.
  private func bounds(of needle: String, in page: Page) -> CGRect? {
    page.ensureLayout(throughY: .infinity)
    let characters = (page.storage.string as NSString).range(of: needle)
    guard characters.location != NSNotFound else { return nil }
    let glyphs = page.layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
    return page.layoutManager.boundingRect(forGlyphRange: glyphs, in: page.container)
  }

  // MARK: Characters

  @Test func controlCharactersInTextShowAsSymbolsAndNeverBreakTheParagraph() {
    let text = builtText("a\u{0B}b\u{0C}c\u{85}d\u{2028}e\u{2029}f\u{07}g\u{1B}h\u{7F}i\n").string
    #expect(text == "a\u{240B}b\u{240C}c d e f\u{2407}g\u{241B}h\u{2421}i\n")
  }

  @Test func aTabInTextIsASpace() {
    #expect(builtText("one\ttwo\n\n| a\tb |\n|---|\n").string.hasPrefix("one two\n"))
  }

  @Test func controlCharactersInCodeShowAsSymbolsAndKeepTheirLine() {
    let text = builtText("```\na\u{0C}b\u{0B}c\n```\n\nInline `x\u{0B}y`\n").string
    #expect(text.contains("a\u{240C}b\u{240B}c\n"))
    #expect(text.contains("x\u{240B}y"))
  }

  @Test func aTabInCodeIndentsToTheNextStopOfFourColumns() throws {
    let page = page("```\n\tx\n    y\nab\tz\n    w\n```\n")
    let x = try #require(bounds(of: "x", in: page)), y = try #require(bounds(of: "y", in: page))
    let z = try #require(bounds(of: "z", in: page)), w = try #require(bounds(of: "w", in: page))
    #expect(abs(x.minX - y.minX) < 1)
    #expect(abs(z.minX - w.minX) < 1)
    #expect(page.codeBlockText(0) == "\tx\n    y\nab\tz\n    w")
  }

  @Test func aCodeLineWithTabsIsMeasuredAsWideAsItsColumns() throws {
    let page = page("```\n" + String(repeating: "\t", count: 10) + "x\n```\n")
    let box = try #require(page.codeBoxes.first)
    let x = try #require(bounds(of: "x", in: page))
    #expect(abs(box.textWidth - (x.maxX - typography.codePaddingX)) < 2)
  }

  @Test func tabsPastTheRightEdgeOfACodeBoxStillMoveTheTextOn() {
    let page = page("```\n" + String(repeating: "\t", count: 100) + "x\n```\n")
    #expect(page.storage.string.contains(String(repeating: " ", count: 400) + "x"))
  }

  // MARK: Blocks

  @Test func aTableCellWithABreakTagIsTallEnoughForBothLines() throws {
    let page = page("| h |\n|---|\n| a<br>b |\n")
    var table: TableAttachmentCell?
    page.storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: page.storage.length)) { value, _, _ in
      if let cell = (value as? NSTextAttachment)?.attachmentCell as? TableAttachmentCell { table = cell }
    }
    let cell = try #require(table)
    let text = cell.cells[1][0]
    let needed = text.boundingRect(
      with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]
    ).height
    #expect(cell.rowHeights[1] - 2 * typography.tableCellPaddingY >= needed.rounded(.up))
  }

  @Test func aWideTableKeepsEachColumnAsWideAsItsLongestWordWhileOthersCanGive() {
    let widths = TableAttachmentCell.fit([400, 60, 600], minimum: [100, 60, 80], into: 500)
    #expect(widths[0] >= 100 && widths[1] == 60 && widths[2] >= 80 && widths.reduce(0, +) <= 500, "\(widths)")
    // A column of short words keeps them whole while a long description wraps.
    #expect(TableAttachmentCell.fit([120, 900], minimum: [120, 90], into: 500) == [120, 380])
  }

  @Test func whenTheLongestWordsAreTooWideOnlyTheWidestBreak() {
    let widths = TableAttachmentCell.fit([800, 60, 900], minimum: [700, 60, 800], into: 500)
    #expect(widths[1] == 60 && widths[0] < 700 && widths[2] < 800 && widths.reduce(0, +) <= 500, "\(widths)")
  }

  @Test func rawHTMLBlockLinesWrapInsteadOfRunningPastTheColumn() {
    let html = "<table><tr><td><img src=\"" + String(repeating: "a", count: 300) + "\" alt=\"logo\"></td></tr></table>"
    let style = paragraphStyle(of: "<table>", in: builtText(html + "\n"))
    #expect(style?.lineBreakMode == .byWordWrapping || style?.lineBreakMode == .byCharWrapping)
  }

  @Test func deepNestingLeavesAtLeastHalfTheColumnForText() {
    let half = typography.contentWidth / 2
    for markdown in [
      String(repeating: "> ", count: 60) + "deep\n", String(repeating: "* ", count: 60) + "deep\n",
      String(repeating: "1. ", count: 60) + "deep\n", (0..<60).map { String(repeating: "  ", count: $0) + "- l\($0)\n" }.joined(),
    ] {
      let style = paragraphStyle(of: markdown.hasSuffix("deep\n") ? "deep" : "l59", in: builtText(markdown))
      #expect((style?.headIndent ?? .infinity) <= half, "\(markdown.prefix(12))")
    }
  }

  @Test func deeplyNestedListMarkersStayLeftOfTheirText() throws {
    let page = page(String(repeating: "* ", count: 40) + "deep\n")
    let text = try #require(bounds(of: "deep", in: page))
    var markers: [CGFloat] = []
    page.storage.enumerateAttribute(.blockDecorations, in: NSRange(location: 0, length: page.storage.length)) { value, _, _ in
      for decoration in (value as? BlockDecorations)?.decorations ?? [] {
        if case .listMarker(let marker) = decoration.style { markers.append(decoration.indent + marker.size) }
      }
    }
    #expect(!markers.isEmpty && markers.allSatisfy { $0 <= text.minX })
  }

  // MARK: Right to left

  @Test func aRightToLeftParagraphIsSetRightToLeftAndRightAligned() {
    let text = builtText("שלום עולם, hello.\n\nHello שלום.\n")
    let hebrew = paragraphStyle(of: "שלום עולם", in: text), english = paragraphStyle(of: "Hello", in: text)
    #expect(hebrew?.baseWritingDirection == .rightToLeft && hebrew?.alignment == .right)
    #expect(english?.baseWritingDirection == .leftToRight && english?.alignment != .right)
  }

  @Test func rightToLeftListTextStaysRightOfItsMarker() throws {
    for markdown in ["- עברית כאן\n", "- [ ] משימה\n"] {
      let page = page(markdown)
      let needle = String(markdown.split(separator: " ").last!.dropLast())
      let text = try #require(bounds(of: needle, in: page))
      var markerRight: CGFloat = 0
      page.storage.enumerateAttribute(.blockDecorations, in: NSRange(location: 0, length: page.storage.length)) { value, _, _ in
        for decoration in (value as? BlockDecorations)?.decorations ?? [] {
          if case .listMarker(let marker) = decoration.style { markerRight = decoration.indent + marker.size }
        }
      }
      #expect(text.minX >= markerRight, "\(markdown)")
    }
  }

  @Test func aNumberedItemInARightToLeftScriptKeepsItsNumberColumnLeftToRight() {
    let style = paragraphStyle(of: "عنصر", in: builtText("1. عنصر قائمة\n"))
    #expect(style?.baseWritingDirection == .leftToRight && style?.tabStops.count == 2)
  }
}
